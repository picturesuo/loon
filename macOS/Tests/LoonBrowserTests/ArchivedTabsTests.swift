// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The Library's Archived Tabs, driven hidden through the real window, menu item, launcher, field editor, table and
/// buttons.
@MainActor
final class ArchivedTabsTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var home: SpaceID { window.spaceID }
    var profile: ProfileID { window.profileID }
    var shelf: ShelfController { window.shelf! }
    var archive: ArchivedTabsView { shelf.view.archive }
    var nsWindow: NSWindow { window.window! }

    // MARK: Helpers

    func url(_ path: String) -> URL { server.url(path) }

    var titles: [String] { archive.tabs.map(\.title) }

    var searchIsFocused: Bool {
        archive.search.currentEditor() != nil && (nsWindow.firstResponder as? NSTextView) === archive.search.currentEditor()
    }

    /// Types into the archive's search through its field editor, as a person would.
    func type(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let editor = try XCTUnwrap(archive.search.currentEditor() as? NSTextView, "the search field is editing", file: file, line: line)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    func command(_ selector: Selector, file: StaticString = #filePath, line: UInt = #line) throws {
        let editor = try XCTUnwrap(archive.search.currentEditor() as? NSTextView, "the search field is editing", file: file, line: line)
        editor.doCommand(by: selector)
    }

    func key(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        if modifiers.contains(.command),
           nsWindow.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return }
        nsWindow.sendEvent(event)
    }

    func tab(_ title: String, file: StaticString = #filePath, line: UInt = #line) throws -> ArchivedTab {
        try XCTUnwrap(archive.tabs.first { $0.title == title }, "“\(title)” is listed", file: file, line: line)
    }

    func cell(_ title: String, file: StaticString = #filePath, line: UInt = #line) throws -> ArchivedTabCellView {
        let row = try XCTUnwrap(archive.row(of: try tab(title, file: file, line: line).id), file: file, line: line)
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        return try XCTUnwrap(archive.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? ArchivedTabCellView,
                             file: file, line: line)
    }

    /// A Work space beside the window's Studio, and archived tabs closed in each, through core commands.
    struct Seed { var work: SpaceID; var old: NodeID; var lost: NodeID; var cafe: NodeID }

    func seed() throws -> Seed {
        let seed = Seed(work: SpaceID(), old: NodeID(), lost: NodeID(), cafe: NodeID())
        try browser.tryPerform([
            .renameSpace(home, name: "Studio"),
            .createSpace(id: seed.work, profileID: profile, name: "Work"),
            .openTab(id: seed.old, url: url("/page/old"), title: "Old Thing", at: Location(.temporary(home))),
            .closeTab(seed.old),
            .openTab(id: seed.lost, url: url("/page/inbox"), title: "Inbox", at: Location(.temporary(seed.work))),
            .closeTab(seed.lost),
            .openTab(id: seed.cafe, url: url("/page/menu"), title: "Un Café", at: Location(.temporary(home))),
            .closeTab(seed.cafe),
            .openTab(url: url("/page/scratch"), title: "Scratch", at: Location(.temporary(home))),
            .selectSpace(home),
        ])
        return seed
    }

    /// A second profile with one archived tab, created without changing what the window shows.
    func addOtherProfile() throws -> (profile: ProfileID, space: SpaceID, tab: NodeID) {
        let other = ProfileID(), space = SpaceID(), tab = NodeID()
        try browser.tryPerform([
            .createProfile(id: other, name: "Guest", firstSpaceID: space, firstSpaceName: "Elsewhere"),
            .openTab(id: tab, url: url("/page/guest"), title: "Guest Only", at: Location(.temporary(space))),
            .closeTab(tab),
            .selectSpace(home),
        ])
        profileIDs.insert(other.rawValue)
        return (other, space, tab)
    }

    // MARK: Ways in

    /// History > Show Library keeps ⇧⌘L, with no other item on it, and opens the sidebar Library on Archived tabs
    /// with its search holding the keyboard; no separate Library window is made.
    func testShowLibraryOpensTheSidebarLibraryOnArchivedTabsWithItsSearchFocused() throws {
        _ = try seed()
        let menu = MainMenu.make()
        let history = try XCTUnwrap(menu.item(withTitle: "History")?.submenu)
        let item = try XCTUnwrap(history.item(withTitle: "Show Library"))
        XCTAssertEqual(item.keyEquivalent, "l")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command, .shift])
        var shortcuts: [String: [String]] = [:]
        func collect(_ menu: NSMenu) {
            for entry in menu.items {
                if !entry.keyEquivalent.isEmpty {
                    shortcuts["\(entry.keyEquivalentModifierMask.rawValue)|\(entry.keyEquivalent)", default: []].append(entry.title)
                }
                if let submenu = entry.submenu { collect(submenu) }
            }
        }
        collect(menu)
        XCTAssertEqual(shortcuts["\(NSEvent.ModifierFlags([.command, .shift]).rawValue)|l"], ["Show Library"])

        let windowsBefore = NSApp.windows.count
        try performMenu("History", "Show Library")
        XCTAssertTrue(shelf.isOpen)
        XCTAssertEqual(shelf.section, .archived)
        XCTAssertTrue(searchIsFocused, "the archive's search has the keyboard")
        XCTAssertFalse(archive.isHidden)
        XCTAssertTrue(shelf.view.grid.enclosingScrollView?.isHidden == true, "the file grid is not shown")
        XCTAssertEqual(NSApp.windows.count, windowsBefore, "no Library window was made")
        XCTAssertEqual(shelf.view.accessibilityLabel(), "Library")

        // Opened on Downloads, Show Library moves it to Archived Tabs and gives the search the keyboard.
        shelf.close(restoringFocus: false)
        window.showDownloads(nil)
        XCTAssertEqual(shelf.section, .downloads)
        try performMenu("History", "Show Library")
        XCTAssertTrue(shelf.isOpen)
        XCTAssertEqual(shelf.section, .archived)
        XCTAssertTrue(searchIsFocused)

        // The key equivalent itself, as AppKit offers it to the menu bar; hidden test windows are never key, so the
        // installed menu's items act on this window as its responder chain would.
        shelf.close(restoringFocus: false)
        let previousMenu = NSApp.mainMenu
        defer { NSApp.mainMenu = previousMenu }
        func aim(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { aim(submenu) } else if let action = item.action, window.responds(to: action) { item.target = window }
            }
        }
        aim(menu)
        NSApp.mainMenu = menu
        let cgEvent = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 37, keyDown: true))
        cgEvent.flags = [.maskCommand, .maskShift]
        let event = try XCTUnwrap(NSEvent(cgEvent: cgEvent))
        let claimedByWindow = nsWindow.performKeyEquivalent(with: event)
        XCTAssertFalse(claimedByWindow, "the window leaves ⇧⌘L to the menu bar")
        if !claimedByWindow { XCTAssertTrue(menu.performKeyEquivalent(with: event), "the menu bar claims ⇧⌘L") }
        XCTAssertTrue(shelf.isOpen, "⇧⌘L opens it")
        XCTAssertEqual(shelf.section, .archived)
        XCTAssertTrue(searchIsFocused)
    }

    func testTheLaunchersLibraryCommandOpensArchivedTabs() throws {
        _ = try seed()
        window.showCommandBar(nil)
        let bar = try XCTUnwrap(window.commandBar)
        bar.setQuery("library")
        XCTAssertEqual(bar.selectedEntry?.title, "Library")
        bar.activateSelection()
        XCTAssertFalse(bar.isOpen)
        let shelf = try XCTUnwrap(window.shelf, "the launcher made the Library")
        XCTAssertTrue(shelf.isOpen)
        XCTAssertEqual(shelf.section, .archived)
        XCTAssertTrue(searchIsFocused)
        // Found by what it holds, too.
        shelf.close(restoringFocus: false)
        window.showCommandBar(nil)
        bar.setQuery("archived")
        XCTAssertEqual(bar.selectedEntry?.title, "Library")
    }

    /// A web app's own window has no sidebar: its ⇧⌘L shows the archive of the app's profile in a browser window.
    func testShowLibraryFromAWebAppWindowOpensItsProfilesBrowserWindow() throws {
        let app = NodeID()
        try browser.tryPerform([.addWebApp(id: app, url: url("/page/notes"), title: "Notes", displayMode: .window,
                                           at: Location(.kept(profile)))])
        let appWindow = try XCTUnwrap(browser.openAppWindow(app))
        appWindow.showLibrary(nil)
        let shelf = try XCTUnwrap(window.shelf, "the browser window showing the profile made its Library")
        XCTAssertTrue(shelf.isOpen, "the browser window showing the profile opened its Library")
        XCTAssertEqual(shelf.section, .archived)
    }

    // MARK: Rail and list

    /// The ask: a rail of Media, Downloads and Archived Tabs down the sidebar's edge, at the sizes measured in Arc.
    func testTheRailChoosesMediaDownloadsOrArchivedTabs() throws {
        _ = try seed()
        _ = try addOtherProfile()
        window.toggleLibrary(nil)
        nsWindow.setContentSize(NSSize(width: 1280, height: 820))
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        let view = shelf.view, rail = view.rail
        func frame(_ part: NSView) -> NSRect {
            let rect = part.convert(part.bounds, to: view)
            return view.isFlipped ? rect : NSRect(x: rect.minX, y: view.bounds.height - rect.maxY, width: rect.width, height: rect.height)
        }
        XCTAssertEqual(rail.buttons.map(\.section), [.media, .downloads, .archived])
        XCTAssertEqual(rail.buttons.map(frame), [NSRect(x: 8, y: 135, width: 97, height: 80), NSRect(x: 8, y: 235, width: 97, height: 80),
                                                NSRect(x: 8, y: 335, width: 97, height: 80)])
        XCTAssertEqual(frame(rail.backButton), NSRect(x: 8, y: 820 - 24 - 16, width: 32, height: 32), "Back at the rail's foot")
        XCTAssertEqual(frame(view.scroll).minX, 112, "the list starts beside the rail")
        XCTAssertEqual(frame(view.scroll).width, 304)
        XCTAssertEqual(frame(view.search).origin, NSPoint(x: 120, y: 10))
        XCTAssertEqual(frame(view.dateFilter).maxX, 408, "the search and its filter end where the rows do")
        XCTAssertEqual(rail.chosen, .media)

        let archived = rail.button(for: .archived)
        XCTAssertEqual(archived.accessibilityRole(), .radioButton)
        archived.performClick(nil)
        XCTAssertEqual(shelf.section, .archived)
        XCTAssertEqual(rail.chosen, .archived)
        XCTAssertEqual(archived.accessibilityValue() as? Int, 1)
        XCTAssertFalse(archive.isHidden)
        XCTAssertEqual(archive.tabs.count, 3, "this profile's three archived tabs, not the other profile's")
        XCTAssertTrue(view.search.isHidden && view.dateFilter.isHidden && view.captureButton.isHidden && view.scroll.isHidden
                      && view.downloadsScroll.isHidden)
        XCTAssertFalse(rail.backButton.isHidden, "Back stays at the foot")
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(frame(archive.search), NSRect(x: 120, y: 10, width: 288, height: 36), "the archive's search spans the list")
        rail.button(for: .media).performClick(nil)
        XCTAssertEqual(shelf.section, .media)
        XCTAssertTrue(archive.isHidden)
        XCTAssertFalse(view.search.isHidden)
    }

    /// In a short window the gaps between the rail's buttons give way before the buttons do.
    func testTheRailFitsAShortWindow() {
        func fit(_ height: CGFloat) -> [CGFloat] {
            let fit = LibraryRail.fit(3, inHeight: height)
            return [fit.button, fit.gap]
        }
        XCTAssertEqual(fit(820), [80, 20])
        XCTAssertEqual(fit(443), [80, 10])
        XCTAssertEqual(fit(440), [80, 8])
        XCTAssertEqual(fit(420), [73, 8])
        XCTAssertEqual(fit(300), [56, 8], "and stop at 56 pt")
    }

    /// The plan's rows: grouped Today, Yesterday and by date, newest first; 56 pt, a 16 pt icon, the title over the
    /// site and the space it was closed in; only the selected row shows Restore.
    func testRowsAreGroupedByDayNewestFirstWithTheSiteAndSpace() throws {
        let work = SpaceID()
        try browser.tryPerform([.renameSpace(home, name: "Studio"), .createSpace(id: work, profileID: profile, name: "Work")])
        let calendar = Calendar.autoupdatingCurrent
        let now = Date(), today = calendar.startOfDay(for: now)
        let yesterday = today.addingTimeInterval(-3 * 3600)
        let earlier = calendar.date(byAdding: .day, value: -4, to: today)!.addingTimeInterval(9 * 3600)
        let ids = (0..<4).map { _ in NodeID() }
        // Closed at known times through the store itself, as the browser closes tabs.
        let spaces = [home, work]
        profileIDs.formUnion(state.profiles.keys.map(\.rawValue))
        browser.shutDown()
        var clock = now
        let store = try LoonStore(url: dataDirectory.appending(path: StorageNames.database), clock: { clock })
        for (index, (title, at, space)) in [("Earlier page", earlier, 1), ("Yesterday page", yesterday, 0),
                                             ("Morning page", max(today, now.addingTimeInterval(-120)), 1),
                                             ("Latest page", max(today, now.addingTimeInterval(-60)), 0)].enumerated() {
            clock = at
            try store.perform([.openTab(id: ids[index], url: url("/page/\(index)"), title: title, at: Location(.temporary(spaces[space]))),
                               .closeTab(ids[index])])
        }
        store.close()
        try openBrowser()
        window = browser.openWindow(space: home)

        window.showLibrary(nil)
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        let headings = archive.rows.compactMap { if case .heading(let text) = $0 { text } else { nil } }
        XCTAssertEqual(headings, ["Today", "Yesterday", formatter.string(from: earlier)])
        XCTAssertEqual(titles, ["Latest page", "Morning page", "Yesterday page", "Earlier page"], "newest first")

        let host = try XCTUnwrap(url("/").host())
        let latest = try cell("Latest page"), morning = try cell("Morning page")
        XCTAssertEqual(latest.titleLabel.stringValue, "Latest page")
        XCTAssertEqual(latest.detailLabel.stringValue, "\(host) · Studio")
        XCTAssertEqual(morning.detailLabel.stringValue, "\(host) · Work")
        latest.layoutSubtreeIfNeeded()
        XCTAssertEqual(latest.titleLabel.frame.minX, latest.detailLabel.frame.minX, "the site and space sit under the title")
        XCTAssertGreaterThanOrEqual(latest.titleLabel.frame.minY, latest.detailLabel.frame.maxY)
        XCTAssertEqual(latest.icon.frame.size, NSSize(width: 16, height: 16))
        XCTAssertEqual(archive.table.rect(ofRow: try XCTUnwrap(archive.row(of: ids[3]))).height, 56)
        XCTAssertEqual(archive.table.rect(ofRow: 0).height, DayHeadingView.height)
        XCTAssertEqual(archive.selectedTab?.title, "Latest page", "the newest tab is selected")
        XCTAssertFalse(latest.restoreButton.isHidden, "the selected row shows Restore")
        XCTAssertTrue(morning.restoreButton.isHidden, "other rows do not")
        XCTAssertEqual(latest.restoreButton.title, "Restore")
        XCTAssertLessThanOrEqual(latest.titleLabel.frame.maxX, latest.restoreButton.frame.minX, "the title stops before Restore")

        try command(#selector(NSResponder.moveDown(_:)))
        XCTAssertTrue(try cell("Latest page").restoreButton.isHidden)
        XCTAssertFalse(try cell("Morning page").restoreButton.isHidden, "Restore follows the selection")
        XCTAssertEqual(archive.accessibilityLabel(), "Archived Tabs", "the view is named as the rail names it")
    }

    // MARK: Search

    /// docs/library.md's rules: every word in the title, the address or the space, ignoring case and accents.
    func testSearchMatchesEveryWordInTheTitleAddressOrSpaceIgnoringCaseAndAccents() throws {
        _ = try seed()
        window.showLibrary(nil)
        XCTAssertEqual(Set(titles), ["Old Thing", "Inbox", "Un Café"])
        try type("OLD")
        XCTAssertEqual(titles, ["Old Thing"], "case is ignored")
        try type("page/inbox")
        XCTAssertEqual(titles, ["Inbox"], "the address matches")
        try type("work")
        XCTAssertEqual(titles, ["Inbox"], "the space it was closed in matches")
        try type("cafe")
        XCTAssertEqual(titles, ["Un Café"], "accents are ignored")
        try type("studio thing")
        XCTAssertEqual(titles, ["Old Thing"], "every word must match")
        try type("studio inbox")
        XCTAssertEqual(titles, [], "a word that matches another tab does not count")
        XCTAssertEqual(archive.emptyText, "No matching tabs")
        XCTAssertNil(archive.selectedTab)

        // Escape clears the search first, then returns to the tabs.
        try command(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(shelf.isOpen)
        XCTAssertEqual(archive.search.stringValue, "")
        XCTAssertEqual(titles.count, 3)
        try command(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(shelf.isOpen)

        // A profile with an empty archive says how tabs get there.
        try browser.tryPerform([.deleteArchived(state.archiveEntries(in: profile).map(\.id))])
        window.showLibrary(nil)
        XCTAssertEqual(titles, [])
        XCTAssertEqual(archive.emptyText, "No archived tabs")
    }

    /// Review of this change: each opening starts at the newest tab, a new search scrolls its selection into view
    /// (Return acts on the selection), files count as seen only when their section shows, and choosing a section takes
    /// the keyboard out of the one that hides.
    func testEachOpeningStartsAtTheNewestTabAndLeavesTheFilesAlone() throws {
        _ = try seed()
        var commands: [Command] = []
        for index in 0..<40 {
            let id = NodeID()
            commands += [.openTab(id: id, url: url("/page/many-\(index)"), title: "Many \(index)", at: Location(.temporary(home))),
                         .closeTab(id)]
        }
        try browser.tryPerform(commands)
        window.showLibrary(nil)
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        let newest = try XCTUnwrap(archive.selectedTab)
        func selectionIsInView() -> Bool {
            archive.table.visibleRect.intersects(archive.table.rect(ofRow: archive.table.selectedRow))
        }
        // The oldest tab, at the bottom, chosen and scrolled to; then the Library closes and opens again.
        archive.select(row: archive.rows.count - 1, scroll: true)
        XCTAssertNotEqual(archive.selectedTab?.id, newest.id)
        shelf.close(restoringFocus: false)
        window.showLibrary(nil)
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(archive.selectedTab?.id, newest.id, "a new opening starts at the newest tab")
        XCTAssertTrue(selectionIsInView())
        XCTAssertTrue(archive.table.visibleRect.contains(archive.table.rect(ofRow: 0)), "with the first day's heading in view")
        // Show Library while open on Archived tabs starts there too.
        archive.select(row: archive.rows.count - 1, scroll: true)
        window.showLibrary(nil)
        XCTAssertEqual(archive.selectedTab?.id, newest.id)

        // A selection kept through a search change is scrolled to: the bottom row chosen, the list scrolled to
        // its top, then a search listing the same rows.
        try type("Many")
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        archive.select(row: archive.rows.count - 1, scroll: true)
        archive.table.scrollRowToVisible(0)
        XCTAssertFalse(selectionIsInView())
        try type("Many ")
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(selectionIsInView(), "Return acts on a tab in view")

        // Archived Tabs and Downloads leave a new screenshot's dot as it was; Media clears it.
        shelf.close(restoringFocus: false)
        let screenshot = Screenshot(file: dataDirectory.appending(path: "Screenshot 2026-12-07 at 5.22.19 PM.png"), takenAt: Date())
        browser.screenshots.append(screenshot)
        window.unseenDownloads.insert(screenshot.id)
        window.showLibrary(nil)
        shelf.choose(.downloads)
        XCTAssertEqual(window.unseenDownloads, [screenshot.id], "the screenshot was not shown")
        shelf.choose(.media)
        XCTAssertTrue(window.unseenDownloads.isEmpty, "Media showed it")

        // The keyboard leaves the search, the date filter or Capture Page when Archived Tabs takes their place.
        for holder in [shelf.view.search, shelf.view.dateFilter, shelf.view.captureButton] as [NSView] {
            shelf.choose(.media)
            XCTAssertTrue(nsWindow.makeFirstResponder(holder))
            shelf.choose(.archived)
            // On the rail's Archived Tabs, never left on the window as a hidden control's would be.
            XCTAssertTrue(nsWindow.firstResponder === shelf.view.rail.button(for: .archived),
                          "\(holder.identifier?.rawValue ?? "\(holder)") handed the keyboard on, now \(String(describing: nsWindow.firstResponder))")
        }
    }

    // MARK: Keyboard

    func testKeyboardPathsMoveRestoreAndGoRoundTheLibrary() throws {
        try answerTabAndSpaceAsTheActiveApp()
        let ids = try seed()
        window.showLibrary(nil)
        let first = try XCTUnwrap(archive.selectedTab)
        try command(#selector(NSResponder.moveDown(_:)))
        let second = try XCTUnwrap(archive.selectedTab)
        XCTAssertNotEqual(second.id, first.id, "Down moves to the next tab")
        try command(#selector(NSResponder.moveUp(_:)))
        try command(#selector(NSResponder.moveUp(_:)))
        XCTAssertEqual(archive.selectedTab?.id, first.id, "Up stops at the first tab, never on a heading")

        // The Tab loop: the chosen rail button, the search, the list and Back; the hidden file controls are passed over.
        let back = shelf.view.rail.backButton
        let loop: [NSView] = [shelf.view.rail.button(for: .archived), archive.search, archive.table]
        XCTAssertTrue(nsWindow.makeFirstResponder(archive.table))
        for expected in [back] + loop {
            try key("\t", keyCode: 48)
            let reached = expected === archive.search ? searchIsFocused : nsWindow.firstResponder === expected
            XCTAssertTrue(reached, "Tab reaches \(expected.identifier?.rawValue ?? "\(expected)"), not \(String(describing: nsWindow.firstResponder))")
        }
        XCTAssertTrue(nsWindow.firstResponder === archive.table)
        try key("\u{F701}", keyCode: 125)
        XCTAssertEqual(archive.selectedTab?.id, second.id, "Down in the list moves too")
        try key("f", keyCode: 3, modifiers: .command)
        XCTAssertTrue(searchIsFocused, "Command-F from the list focuses the archive's search")

        // Return in the search restores the selected tab once.
        try type("old")
        let studio = home
        XCTAssertNotNil(state.archive[ids.old], "still archived before Return")
        let before = state.children(of: .temporary(studio)).map(\.title)
        try command(#selector(NSResponder.insertNewline(_:)))
        XCTAssertNil(state.archive[ids.old])
        let after = state.children(of: .temporary(studio)).map(\.title)
        // Once, at the top; the window's untitled new tab may give way to it, as it does to any opened tab.
        XCTAssertEqual(after.filter { $0 == "Old Thing" }.count, 1, "one tab came back: \(before) then \(after)")
        XCTAssertEqual(after.first, "Old Thing")
        XCTAssertFalse(shelf.isOpen, "the Library returns to the tabs")
        XCTAssertEqual(window.selectedNodeID, ids.old)

        // Return in the list.
        window.showLibrary(nil)
        try type("inbox")
        XCTAssertTrue(nsWindow.makeFirstResponder(archive.table))
        try key("\r", keyCode: 36)
        XCTAssertNil(state.archive[ids.lost])
        XCTAssertEqual(window.selectedNodeID, ids.lost)

        // Escape in the list returns to the tabs without restoring.
        window.showLibrary(nil)
        XCTAssertTrue(nsWindow.makeFirstResponder(archive.table))
        try key("\u{1b}", keyCode: 53)
        XCTAssertFalse(shelf.isOpen)
        XCTAssertNotNil(state.archive[ids.cafe])
    }

    func testADoubleClickOrRestoreRestoresThatRow() throws {
        let ids = try seed()
        window.showLibrary(nil)
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        let row = try XCTUnwrap(archive.row(of: ids.lost))
        let rect = archive.table.rect(ofRow: row)
        let point = archive.table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 2, pressure: 1))
        archive.table.mouseDown(with: event)
        XCTAssertNil(state.archive[ids.lost], "the double-clicked tab was restored")
        XCTAssertEqual(window.selectedNodeID, ids.lost)

        window.showLibrary(nil)
        try type("café")
        try cell("Un Café").restoreButton.performClick(nil)
        XCTAssertNil(state.archive[ids.cafe])
        XCTAssertEqual(window.selectedNodeID, ids.cafe)
        XCTAssertFalse(shelf.isOpen)
    }

    // MARK: Restoring

    func testRestoringReturnsTheTabToTheTopOfItsSpaceInOneCommandAndSurvivesRestart() throws {
        let ids = try seed()
        let studio = home
        try browser.tryPerform([.openTab(url: url("/page/top"), title: "Already open", at: Location(.temporary(studio), index: 0))])
        window.showLibrary(nil)
        try type("old")
        XCTAssertTrue(shelf.restore(try tab("Old Thing")))

        XCTAssertNil(state.archive[ids.old], "the archive entry left in the same transaction")
        XCTAssertEqual(state.nodes[ids.old]?.container, .temporary(studio), "its own space")
        XCTAssertEqual(state.children(of: .temporary(studio)).first?.id, ids.old, "at the top of the space's tabs")
        XCTAssertEqual(state.nodes[ids.old]?.title, "Old Thing")
        XCTAssertEqual(window.selectedNodeID, ids.old, "and shown")
        window.showLibrary(nil)
        XCTAssertFalse(titles.contains("Old Thing"), "it left the list")

        // An archived tab of another space goes back there, and the window follows it.
        XCTAssertTrue(shelf.restore(try tab("Inbox")))
        XCTAssertEqual(state.nodes[ids.lost]?.container, .temporary(ids.work))
        XCTAssertEqual(window.spaceID, ids.work)
        XCTAssertEqual(window.selectedNodeID, ids.lost)

        try relaunch()
        XCTAssertNil(browser.state.archive[ids.old])
        XCTAssertEqual(browser.state.nodes[ids.old]?.container, .temporary(studio))
        XCTAssertEqual(browser.state.nodes[ids.old]?.url, url("/page/old"))
        XCTAssertNil(browser.state.archive[ids.lost])
        window.showLibrary(nil)
        XCTAssertEqual(titles, ["Un Café"], "after relaunch only the tab never restored is archived")
    }

    func testRestoringWhenItsSpaceWasDeletedUsesTheShownSpaceAndSaysSo() throws {
        let ids = try seed()
        let other = try addOtherProfile()
        try browser.tryPerform([.deleteSpace(ids.work)])
        XCTAssertNil(state.archive[ids.lost]?.spaceID, "the archive entry lost its space")
        window.showLibrary(nil)
        let lost = try tab("Inbox")
        XCTAssertEqual(lost.detail, "\(url("/").host() ?? "") · Space deleted")
        XCTAssertTrue(shelf.restore(lost))

        XCTAssertNil(state.archive[ids.lost])
        XCTAssertEqual(state.nodes[ids.lost]?.container, .temporary(home), "the space the window shows")
        XCTAssertEqual(state.children(of: .temporary(home)).first?.id, ids.lost, "at its top")
        XCTAssertEqual(state.profileID(ofNode: ids.lost), profile, "never another profile")
        XCTAssertNotEqual(state.profileID(ofNode: ids.lost), other.profile)
        XCTAssertEqual(window.selectedNodeID, ids.lost)
        XCTAssertEqual(window.sidebar.noticeView.text, "Its space was deleted, so “Inbox” was restored to Studio.")
    }

    /// Each window lists its own profile's archive; there is no profile popup, and a tab of another profile is
    /// never restored into this one.
    func testEachWindowListsOnlyItsProfilesArchiveAndRefusesAnother() throws {
        _ = try seed()
        let other = try addOtherProfile()
        let guestWindow = browser.openWindow(space: other.space)
        XCTAssertEqual(guestWindow.profileID, other.profile)
        guestWindow.showLibrary(nil)
        let guestShelf = try XCTUnwrap(guestWindow.shelf)
        XCTAssertEqual(guestShelf.view.archive.tabs.map(\.title), ["Guest Only"])
        window.showLibrary(nil)
        XCTAssertFalse(titles.contains("Guest Only"))

        let guestTab = try XCTUnwrap(guestShelf.view.archive.tabs.first)
        let nodes = state.nodes.count
        XCTAssertFalse(shelf.restore(guestTab), "this window refuses the other profile's tab")
        XCTAssertEqual(state.nodes.count, nodes)
        XCTAssertNotNil(state.archive[other.tab])
        XCTAssertEqual(archive.feedback, "“Guest Only” is no longer in this profile’s archive.")

        XCTAssertTrue(guestShelf.restore(guestTab))
        XCTAssertEqual(state.nodes[other.tab]?.container, .temporary(other.space))
        XCTAssertEqual(state.profileID(ofNode: other.tab), other.profile)
    }

    func testStaleRowsRefuseInsteadOfActingOnOtherData() throws {
        let ids = try seed()
        window.showLibrary(nil)
        let old = try tab("Old Thing"), inbox = try tab("Inbox")

        // Deleted from the archive after the list was drawn.
        try browser.tryPerform([.deleteArchived([ids.lost])], refresh: false)
        let nodes = state.nodes.count
        XCTAssertFalse(shelf.restore(inbox))
        XCTAssertEqual(state.nodes.count, nodes, "nothing was created")
        XCTAssertEqual(archive.feedback, "“Inbox” is no longer in this profile’s archive.")
        XCTAssertFalse(archive.feedbackLabel.isHidden)
        XCTAssertFalse(titles.contains("Inbox"), "the list refreshed")
        XCTAssertTrue(shelf.isOpen)

        // Restored elsewhere: a second restore must not make a second tab.
        try browser.tryPerform([.restoreArchived(ids.old, at: Location(.temporary(home), index: 0))], refresh: false)
        let afterRestore = state.nodes.count
        XCTAssertFalse(shelf.restore(old))
        XCTAssertEqual(state.nodes.count, afterRestore, "no second tab")
        XCTAssertEqual(state.nodes.values.filter { $0.title == "Old Thing" }.count, 1)

        // Typing clears the message.
        try type("caf")
        XCTAssertNil(archive.feedback)
        XCTAssertTrue(archive.feedbackLabel.isHidden)
    }

    // MARK: Deleting

    /// People can delete single archived tabs in the Library: Delete or Forward Delete in the list deletes the
    /// selected tab and selects the one listed after it, or the one before when it was last, and a row's menu offers
    /// Delete beside Restore for the row under the pointer. The rest of the archive, and another profile's, stay, and a
    /// deleted tab stays deleted after a relaunch.
    func testTheDeleteKeysAndARowsMenuDeleteSingleArchivedTabs() throws {
        let ids = try seed()
        let other = try addOtherProfile()
        window.showLibrary(nil)
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        let listed = archive.tabs.map(\.id)
        XCTAssertEqual(Set(listed), [ids.old, ids.lost, ids.cafe])

        archive.select(row: try XCTUnwrap(archive.row(of: listed[1])), scroll: false)
        XCTAssertTrue(nsWindow.makeFirstResponder(archive.table))
        try key("\u{7f}", keyCode: 51)
        XCTAssertNil(state.archive[listed[1]], "Delete deleted the selected tab")
        XCTAssertEqual(archive.tabs.map(\.id), [listed[0], listed[2]], "only it left the list")
        XCTAssertEqual(archive.selectedTab?.id, listed[2], "the tab listed after it is selected for the next Delete")
        XCTAssertNotNil(state.archive[other.tab], "another profile's archive stays")
        XCTAssertTrue(shelf.isOpen, "the Library stays open")
        XCTAssertNil(state.nodes[listed[1]], "nothing was restored")

        try key("\u{F728}", keyCode: 117)
        XCTAssertNil(state.archive[listed[2]], "Forward Delete deletes the tab selected in its place")
        XCTAssertEqual(archive.tabs.map(\.id), [listed[0]])
        XCTAssertEqual(archive.selectedTab?.id, listed[0], "with the last tab gone, the one before it is selected")

        nsWindow.contentView?.layoutSubtreeIfNeeded()
        let rect = archive.table.rect(ofRow: try XCTUnwrap(archive.row(of: listed[0])))
        let point = archive.table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1))
        let menu = try XCTUnwrap(archive.table.menu(for: click))
        XCTAssertEqual(menu.items.map(\.title), ["Restore", "Delete"])
        XCTAssertEqual(archive.selectedTab?.id, listed[0], "the row under the pointer is selected")
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == "Delete" }))
        XCTAssertNil(state.archive[listed[0]])
        XCTAssertEqual(titles, [])
        XCTAssertEqual(archive.emptyText, "No archived tabs")

        try relaunch()
        for id in [ids.old, ids.lost, ids.cafe] { XCTAssertNil(browser.state.archive[id]) }
        XCTAssertNotNil(browser.state.archive[other.tab])
    }
}

// MARK: - Model

/// The archive's rows from plain state: day groups and the search rule.
final class ArchivedTabsModelTests: XCTestCase {
    func testDaysGroupNewestFirstAndSearchIgnoresCaseAndAccents() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        // Noon on 7 December 2026 in New York.
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12)))
        let profile = ProfileID()
        func tab(_ title: String, _ hoursAgo: Double, space: String? = "Home", url: String = "https://example.com/x") -> ArchivedTab {
            ArchivedTab(id: NodeID(), profileID: profile, title: title, url: URL(string: url), spaceID: nil, spaceName: space,
                        archivedAt: now.addingTimeInterval(-hoursAgo * 3600))
        }
        let tabs = [tab("Just now", 0.1), tab("This morning", 11.9), tab("Last night", 12.1), tab("Two days ago", 49)]
        let rows = ArchivedTabs.rows(tabs, calendar: calendar, now: now)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .long
        let shape = rows.map { row -> String in
            switch row {
            case .heading(let text): "# \(text)"
            case .tab(let tab): tab.title
            }
        }
        XCTAssertEqual(shape, ["# Today", "Just now", "This morning", "# Yesterday", "Last night",
                               "# \(formatter.string(from: try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5)))))",
                               "Two days ago"])

        let cafe = tab("Un Café", 1, space: "Réading", url: "https://menu.example/today")
        XCTAssertTrue(ArchivedTabs.matches(cafe, query: "CAFE"))
        XCTAssertTrue(ArchivedTabs.matches(cafe, query: "reading menu.example"))
        XCTAssertTrue(ArchivedTabs.matches(cafe, query: "  "))
        XCTAssertFalse(ArchivedTabs.matches(cafe, query: "cafe elsewhere"), "every word must match")
        XCTAssertEqual(cafe.detail, "menu.example · Réading")
        XCTAssertEqual(tab("Gone", 1, space: nil).detail, "example.com · Space deleted")
    }

    /// The archive, History and the files panel write a day in the time zone of the calendar they are handed. The two
    /// zones are 25 hours apart, so no Mac's own time zone writes both of their days right.
    @MainActor func testDayHeadingsAreWrittenInTheCalendarsTimeZone() throws {
        for zone in ["Pacific/Kiritimati", "Pacific/Pago_Pago"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12)))
            let then = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, minute: 30)))
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateStyle = .long
            let written = formatter.string(from: then)
            let profile = ProfileID(), url = try XCTUnwrap(URL(string: "https://example.com/x"))

            let tab = ArchivedTab(id: NodeID(), profileID: profile, title: "Old", url: url, spaceID: nil, spaceName: "Home",
                                  archivedAt: then)
            XCTAssertEqual(ArchivedTabs.rows([tab], calendar: calendar, now: now), [.heading(written), .tab(tab)], zone)
            let visit = HistoryVisit(id: 1, profileID: profile, url: url, title: "Old", visitedAt: then)
            XCTAssertEqual(HistoryWindowController.rows([visit], calendar: calendar, now: now), [.heading(written), .visit(visit)], zone)
            XCTAssertEqual(ShelfController.byDay([then], date: { $0 }, calendar: calendar, now: now).map(\.title), [written], zone)
        }
    }
}

// MARK: - Packaged app

extension PackagedAppTests {
    /// The packaged app, hidden, opens the sidebar Library on Archived tabs of a library written by LoonCore and
    /// reports what it lists; its window is never visible.
    func testPackagedAppListsArchivedTabsInTheBackground() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-archive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let data = work.appending(path: "data", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)

        let store = try LoonStore(url: data.appending(path: StorageNames.database))
        let space = store.state.selectedSpaceID
        let old = NodeID(), guestTab = NodeID(), other = ProfileID(), otherSpace = SpaceID()
        try store.perform([
            .renameSpace(space, name: "Studio"),
            .openTab(url: server.url("/page/kept"), title: "Kept Page", at: Location(.kept(store.state.selectedProfile.id))),
            .openTab(id: old, url: server.url("/page/old"), title: "Old Page", at: Location(.temporary(space))),
            .closeTab(old),
            .createProfile(id: other, name: "Guest", firstSpaceID: otherSpace, firstSpaceName: "Elsewhere"),
            .openTab(id: guestTab, url: server.url("/page/guest"), title: "Guest Page", at: Location(.temporary(otherSpace))),
            .closeTab(guestTab),
            .selectSpace(space),
        ])
        store.close()

        let screenshot = artifacts().appending(path: "03-packaged-archived-tabs.png")
        let run = try await runPackaged(appPath, data: data, receipt: work.appending(path: "r.json"),
                                        extra: ["--library-screenshot", screenshot.path(percentEncoded: false), "--discard-profile"])
        XCTAssertEqual(run.status, 0, "\(run.receipt)")
        XCTAssertEqual(run.receipt["libraryVisible"] as? Bool, false)
        let library = try XCTUnwrap(run.receipt["library"] as? [String: Any])
        XCTAssertEqual(library["profile"] as? String, "Personal")
        let sections = try XCTUnwrap(library["sections"] as? [[String: Any]])
        XCTAssertEqual(sections.map { $0["section"] as? String }, ["Today"])
        XCTAssertEqual(sections.flatMap { $0["entries"] as? [[String: Any]] ?? [] }.compactMap { $0["title"] as? String }, ["Old Page"])
        XCTAssertFalse("\(library)".contains("Guest"), "no other profile's tabs")
        XCTAssertTrue(FileManager.default.fileExists(atPath: screenshot.path(percentEncoded: false)))
    }
}
