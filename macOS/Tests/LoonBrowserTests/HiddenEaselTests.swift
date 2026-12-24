// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The ask: cut the Easel feature from the app for now, keeping saved easels on disk.
///
/// Each test opens a library that already holds easels, made through LoonCore's commands with a picture file where
/// Loon saved such pictures, and checks two things: the app shows and offers nothing of them, and their rows and
/// files are still there afterwards.
@MainActor
final class HiddenEaselTests: ShortcutTestCase {
    override var startsWithBlankTab: Bool { false }
    var state: BrowserState { browser.state }

    struct Library {
        var profile: ProfileID
        var home: SpaceID
        /// Home's kept items from the top: Trail maps, the Moodboard easel, the Trip folder (the Itinerary sketch
        /// easel, then Ferry times), Bread recipe. Weather is the one temporary tab.
        var maps = NodeID(), moodboard = NodeID(), trip = NodeID(), sketch = NodeID(), ferry = NodeID(), bread = NodeID()
        var weather = NodeID()
        var note = EaselItemID(), picture = EaselItemID(), sketchPicture = EaselItemID()
        var pictureFile: URL, sketchFile: URL
        var pictureBytes: Data
    }

    /// Where Loon saved an easel item's picture: `Profiles/<profile>/Easels/<easel>/<item>.png` in the data folder.
    func pictureFile(profile: ProfileID, easel: NodeID, item: EaselItemID) -> URL {
        dataDirectory.appending(
            path: "Profiles/\(profile.rawValue.uuidString)/Easels/\(easel.rawValue.uuidString)/\(item.rawValue.uuidString).png",
            directoryHint: .notDirectory)
    }

    func write(_ bytes: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: file)
    }

    func bytes(of file: URL) -> Data? { try? Data(contentsOf: file) }

    /// The library an earlier build left: two easels among Home's kept items, one of them in a folder, each with a
    /// picture file, and the Moodboard the last thing the space showed.
    func makeLibrary() throws -> Library {
        let profile = window.profileID, home = window.spaceID
        var library = Library(profile: profile, home: home, pictureFile: dataDirectory, sketchFile: dataDirectory,
                              pictureBytes: try favoriteIconArtwork())
        library.pictureFile = pictureFile(profile: profile, easel: library.moodboard, item: library.picture)
        library.sketchFile = pictureFile(profile: profile, easel: library.sketch, item: library.sketchPicture)
        try browser.tryPerform([
            .openTab(id: library.maps, url: server.url("/page/maps"), title: "Trail maps", at: Location(.kept(home))),
            .createEasel(id: library.moodboard, title: "Moodboard", at: Location(.kept(home))),
            .createFolder(id: library.trip, title: "Trip", at: Location(.kept(home))),
            .createEasel(id: library.sketch, title: "Itinerary sketch", at: Location(.kept(home), parent: library.trip)),
            .openTab(id: library.ferry, url: server.url("/page/ferry"), title: "Ferry times",
                     at: Location(.kept(home), parent: library.trip)),
            .openTab(id: library.bread, url: server.url("/page/bread"), title: "Bread recipe", at: Location(.kept(home))),
            .openTab(id: library.weather, url: server.url("/page/weather"), title: "Weather", at: Location(.temporary(home))),
            .addEaselItem(id: library.note, easel: library.moodboard, content: .note(text: "Paint the hallway green"),
                          frame: EaselFrame(x: 40, y: 60, width: 240, height: 160)),
            .addEaselItem(id: library.picture, easel: library.moodboard, content: .picture,
                          frame: EaselFrame(x: 320, y: 60, width: 300, height: 200)),
            .addEaselItem(id: library.sketchPicture, easel: library.sketch, content: .picture,
                          frame: EaselFrame(x: 0, y: 0, width: 300, height: 200)),
            .activate(library.moodboard),
        ])
        try write(library.pictureBytes, to: library.pictureFile)
        try write(library.pictureBytes, to: library.sketchFile)
        return library
    }

    /// Lets everything already waiting on the main queue run, the launch's file upkeep among it.
    func turnMainQueue() async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    /// Quits and launches again on the same library, reopening one window recorded as showing `selected`.
    func relaunch(reopeningWindowOn selected: NodeID, in space: SpaceID) async throws {
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        browser.shutDown()
        try openBrowser()
        try browser.store.setOpenWindows([WindowPlacement(spaceID: space, selectedNodeID: selected,
                                                          x: 80, y: 80, width: 1100, height: 700)])
        window = browser.restoreWindows()
        await turnMainQueue()
        XCTAssertFalse(browser.launchUpkeepIsPending, "the launch's file upkeep has run")
    }

    /// The nodes the sidebar's outline has rows for, top to bottom.
    func sidebarRows() -> [NodeID] {
        let outline = window.sidebar.outlineView
        return (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? SidebarItem)?.nodeID }
    }

    func everyItem(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(everyItem) ?? []) }
    }

    func type(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let nsWindow = try XCTUnwrap(window.window, file: file, line: line)
        for character in text {
            nsWindow.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: nsWindow.windowNumber, context: nil, characters: String(character),
                charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: 0), file: file, line: line))
        }
    }

    /// What the launcher lists for `text`, typed into it as the keyboard does.
    func launcherTitles(typing text: String, file: StaticString = #filePath, line: UInt = #line) throws -> [String] {
        try performMenu("File", "Search Tabs and Spaces…", file: file, line: line)
        let bar = try XCTUnwrap(window.commandBar, file: file, line: line)
        XCTAssertTrue(bar.isOpen, file: file, line: line)
        try type(text, file: file, line: line)
        XCTAssertEqual(bar.query, text, "the launcher took the typing", file: file, line: line)
        let titles = bar.rows.map(\.title)
        bar.close(restoringFocus: false)
        return titles
    }

    /// The saved easels are in the library and on disk exactly as `makeLibrary` left them.
    func assertEaselsAreSaved(_ library: Library, _ when: String, file: StaticString = #filePath, line: UInt = #line) {
        let moodboard = state.nodes[library.moodboard], sketch = state.nodes[library.sketch]
        XCTAssertEqual(moodboard?.kind, .easel, "\(when): the Moodboard's row is in the library", file: file, line: line)
        XCTAssertEqual(moodboard?.title, "Moodboard", when, file: file, line: line)
        XCTAssertEqual(moodboard?.container, .kept(library.home), when, file: file, line: line)
        XCTAssertNil(moodboard?.parentID, when, file: file, line: line)
        XCTAssertEqual(moodboard?.position, 1, "\(when): second of Home's kept items", file: file, line: line)
        XCTAssertEqual(sketch?.kind, .easel, "\(when): the Itinerary sketch's row is in the library", file: file, line: line)
        XCTAssertEqual(sketch?.title, "Itinerary sketch", when, file: file, line: line)
        XCTAssertEqual(sketch?.parentID, library.trip, "\(when): still in the Trip folder", file: file, line: line)
        XCTAssertEqual(sketch?.position, 0, "\(when): first in the folder", file: file, line: line)

        let note = state.easelItems[library.note], picture = state.easelItems[library.picture]
        XCTAssertEqual(note?.easelID, library.moodboard, when, file: file, line: line)
        XCTAssertEqual(note?.kind, .note, when, file: file, line: line)
        XCTAssertEqual(note?.text, "Paint the hallway green", when, file: file, line: line)
        XCTAssertEqual(note?.frame, EaselFrame(x: 40, y: 60, width: 240, height: 160), when, file: file, line: line)
        XCTAssertEqual(note?.position, 0, when, file: file, line: line)
        XCTAssertEqual(picture?.easelID, library.moodboard, when, file: file, line: line)
        XCTAssertEqual(picture?.kind, .picture, when, file: file, line: line)
        XCTAssertEqual(picture?.frame, EaselFrame(x: 320, y: 60, width: 300, height: 200), when, file: file, line: line)
        XCTAssertEqual(picture?.position, 1, when, file: file, line: line)
        XCTAssertEqual(state.easelItems[library.sketchPicture]?.easelID, library.sketch, when, file: file, line: line)
        XCTAssertEqual(state.easelItems.count, 3, "\(when): no item was added or removed", file: file, line: line)

        XCTAssertEqual(bytes(of: library.pictureFile), library.pictureBytes, "\(when): the Moodboard's picture file",
                       file: file, line: line)
        XCTAssertEqual(bytes(of: library.sketchFile), library.pictureBytes, "\(when): the Itinerary sketch's picture file",
                       file: file, line: line)
    }

    // MARK: Window restoration and navigation

    func testALibraryThatHoldsEaselsOpensWithoutThemAndKeepsThem() async throws {
        let library = try makeLibrary()
        XCTAssertEqual(state.spaces[library.home]?.selectedNodeID, library.moodboard, "the space last showed the Moodboard")

        // The launch reopens the window an earlier build recorded as showing the Moodboard.
        try await relaunch(reopeningWindowOn: library.moodboard, in: library.home)
        assertEaselsAreSaved(library, "after the launch and its upkeep")

        // No easel has a row; the window shows the row below where the Moodboard's would be.
        XCTAssertEqual(sidebarRows(), [library.maps, library.trip, library.ferry, library.bread, library.weather])
        XCTAssertEqual(window.sidebar.row(of: library.moodboard), -1)
        XCTAssertEqual(window.sidebar.row(of: library.sketch), -1)
        XCTAssertEqual(window.selectedNodeID, library.ferry, "the next tab below the Moodboard, inside the open folder")
        XCTAssertNotEqual(window.window?.title, "Moodboard")

        // Asked for by name, as a row's click or a found result would, it is still not shown.
        window.select(node: library.moodboard)
        XCTAssertEqual(window.selectedNodeID, library.ferry)
        window.showFound(node: library.sketch)
        XCTAssertEqual(window.selectedNodeID, library.ferry)

        // The menu bar has no Easel command and nothing on ⌃⇧E, which made a new easel.
        let menuItems = everyItem(of: MainMenu.make())
        XCTAssertTrue(menuItems.contains { $0.title == "New Folder" })
        XCTAssertEqual(menuItems.filter { $0.title.localizedCaseInsensitiveContains("easel") }.map(\.title), [])
        XCTAssertEqual(menuItems.filter { $0.keyEquivalent.lowercased() == "e" && $0.keyEquivalentModifierMask == [.control, .shift] }
            .map(\.title), [])
        installMenu(for: window)
        let controlShiftE = try hardwareKey(14, [.maskControl, .maskShift])
        recorder.performed = []
        XCTAssertFalse(try XCTUnwrap(window.window).performKeyEquivalent(with: controlShiftE))
        XCTAssertNotEqual(NSApp.mainMenu?.performKeyEquivalent(with: controlShiftE), true)
        XCTAssertEqual(recorder.performed, [], "⌃⇧E runs no command")
        XCTAssertEqual(state.nodes.count, 7, "and adds nothing to the four tabs, the folder and the two easels")

        // Neither + nor the menus of the kept items and their rows offer one.
        let bar = window.sidebar.spaceBar
        bar.createButton.performClick(nil)
        let panel = try XCTUnwrap(bar.creationPanel)
        XCTAssertEqual(panel.groups.map { $0.map(\.title) }, [["New Space", "New Folder"], ["New Split", "New Tab"]])
        panel.close()
        XCTAssertEqual(window.contextMenuItems(for: SidebarItem.Section.kept).map(\.title), ["New Folder", "New Web App…"])
        let rowMenus = [library.trip, library.maps].flatMap { window.contextMenuItems(for: $0) }
        XCTAssertFalse(rowMenus.isEmpty)
        XCTAssertEqual(rowMenus.filter { $0.title.localizedCaseInsensitiveContains("easel") }.map(\.title), [])

        // The launcher finds the tab beside an easel, but no easel and no Easel command.
        XCTAssertEqual(try launcherTitles(typing: "ferry").filter { $0 == "Ferry times" }, ["Ferry times"])
        XCTAssertEqual(try launcherTitles(typing: "moodboard").filter { $0.localizedCaseInsensitiveContains("moodboard") && $0 != "moodboard" }, [])
        XCTAssertEqual(try launcherTitles(typing: "itinerary").filter { $0 == "Itinerary sketch" }, [])
        XCTAssertEqual(try launcherTitles(typing: "easel").filter { $0.localizedCaseInsensitiveContains("easel") && $0 != "easel" }, [])
        XCTAssertEqual(window.launcherCommands.map(\.title).filter { $0.localizedCaseInsensitiveContains("easel") }, [])

        // Next Tab walks the four tabs and no easel; ⌘2 and ⌘9 count tabs only.
        var walked: [NodeID?] = []
        for _ in 0..<4 {
            window.selectNextTab(nil)
            walked.append(window.selectedNodeID)
        }
        XCTAssertEqual(walked, [library.bread, library.weather, library.maps, library.ferry])
        window.selectPreviousTab(nil)
        XCTAssertEqual(window.selectedNodeID, library.maps)
        let second = NSMenuItem(), last = NSMenuItem()
        second.tag = 2
        last.tag = 9
        window.selectTabByNumber(last)
        XCTAssertEqual(window.selectedNodeID, library.weather)
        window.selectTabByNumber(second)
        XCTAssertEqual(window.selectedNodeID, library.ferry)

        // The recent tabs switcher has a card for each tab and none for an easel.
        let cards = RecentTabs.cards(in: state, space: library.home, profile: library.profile, shown: window.selectedNodeID)
        XCTAssertEqual(Set(cards.flatMap(\.members)), [library.maps, library.ferry, library.bread, library.weather])

        // Everything saved is still there, now and after another quit and launch.
        assertEaselsAreSaved(library, "after using the window")
        try relaunch()
        await turnMainQueue()
        XCTAssertFalse(browser.launchUpkeepIsPending, "the launch's file upkeep has run")
        assertEaselsAreSaved(library, "after a second launch")
        XCTAssertEqual(sidebarRows(), [library.maps, library.trip, library.ferry, library.bread, library.weather])
        XCTAssertEqual(window.selectedNodeID, library.ferry, "the tab last shown")
    }

    /// A window whose remembered easel is the last of its kept items, with no tab below it, shows the tab above.
    func testAWindowThatShowedTheLastEaselShowsTheTabAboveIt() async throws {
        let home = window.spaceID
        let maps = NodeID(), whiteboard = NodeID()
        try browser.tryPerform([
            .openTab(id: maps, url: server.url("/page/maps"), title: "Trail maps", at: Location(.kept(home))),
            .createEasel(id: whiteboard, title: "Whiteboard", at: Location(.kept(home))),
            .activate(whiteboard),
        ])
        try relaunch()
        XCTAssertEqual(sidebarRows(), [maps])
        XCTAssertEqual(window.selectedNodeID, maps)
        XCTAssertEqual(state.nodes[whiteboard]?.kind, .easel)
    }

    /// Move Up and Move Down step over an easel, which has no row, so one press always moves the row one row.
    func testMovingARowUpOrDownStepsOverAnEasel() throws {
        let home = window.spaceID
        let maps = NodeID(), whiteboard = NodeID(), bread = NodeID()
        try browser.tryPerform([
            .openTab(id: maps, url: server.url("/page/maps"), title: "Trail maps", at: Location(.kept(home))),
            .createEasel(id: whiteboard, title: "Whiteboard", at: Location(.kept(home))),
            .openTab(id: bread, url: server.url("/page/bread"), title: "Bread recipe", at: Location(.kept(home))),
        ])
        XCTAssertEqual(sidebarRows(), [maps, bread])

        window.moveNode(bread, by: -1)
        XCTAssertEqual(sidebarRows(), [bread, maps])
        window.moveNode(bread, by: 1)
        XCTAssertEqual(sidebarRows(), [maps, bread])
        XCTAssertEqual(state.nodes[whiteboard]?.kind, .easel)
        XCTAssertEqual(state.nodes[whiteboard]?.container, .kept(home))
    }

    // MARK: Folder and space changes

    /// A folder shows no row for an easel in it, so deleting the folder leaves the easel where the folder was.
    func testDeletingAFolderKeepsTheEaselInIt() throws {
        let library = try makeLibrary()
        browser.confirmationHandler = { _ in true }

        window.deleteNode(library.trip)
        XCTAssertEqual(browser.confirmationsAsked.map(\.message), [
            "“Trip” holds 1 kept tab and 1 folder. They will be deleted and can’t be restored. Open temporary tabs go to the archive.",
        ])
        XCTAssertNil(state.nodes[library.trip], "the folder is gone")
        XCTAssertNil(state.nodes[library.ferry], "with the kept tab in it")
        XCTAssertEqual(sidebarRows(), [library.maps, library.bread, library.weather])

        let sketch = state.nodes[library.sketch]
        XCTAssertEqual(sketch?.kind, .easel)
        XCTAssertEqual(sketch?.title, "Itinerary sketch")
        XCTAssertEqual(sketch?.container, .kept(library.home))
        XCTAssertNil(sketch?.parentID)
        XCTAssertEqual(sketch?.position, 2, "where the folder was: after Trail maps and the Moodboard")
        XCTAssertEqual(state.nodes[library.bread]?.position, 3)
        XCTAssertEqual(state.easelItems[library.sketchPicture]?.easelID, library.sketch)
        XCTAssertEqual(bytes(of: library.sketchFile), library.pictureBytes)
        XCTAssertEqual(bytes(of: library.pictureFile), library.pictureBytes)
    }

    /// A space shows no row for its easels, so deleting it moves them to the profile's first other space.
    func testDeletingASpaceKeepsItsEasels() throws {
        let library = try makeLibrary()
        let work = try XCTUnwrap(window.createSpace(in: library.profile, name: "Work"))
        let plans = NodeID(), whiteboard = NodeID(), sprint = NodeID(), drawing = EaselItemID()
        try browser.tryPerform([
            .createFolder(id: plans, title: "Plans", at: Location(.kept(work))),
            .createEasel(id: whiteboard, title: "Whiteboard", at: Location(.kept(work), parent: plans)),
            .openTab(id: sprint, url: server.url("/page/sprint"), title: "Sprint board", at: Location(.kept(work))),
            .addEaselItem(id: drawing, easel: whiteboard, content: .picture, frame: EaselFrame(x: 10, y: 10, width: 300, height: 200)),
        ])
        let drawingFile = pictureFile(profile: library.profile, easel: whiteboard, item: drawing)
        try write(library.pictureBytes, to: drawingFile)
        browser.confirmationHandler = { _ in true }

        window.deleteSpace(work)
        XCTAssertEqual(browser.confirmationsAsked.map(\.message), [
            "“Work” holds 1 kept tab and 1 folder. They will be deleted and can’t be restored. Open temporary tabs go to the archive.",
        ])
        XCTAssertNil(state.spaces[work], "the space is gone")
        XCTAssertNil(state.nodes[plans])
        XCTAssertNil(state.nodes[sprint])

        let kept = state.nodes[whiteboard]
        XCTAssertEqual(kept?.kind, .easel)
        XCTAssertEqual(kept?.title, "Whiteboard")
        XCTAssertEqual(kept?.container, .kept(library.home), "Home is the profile's other space")
        XCTAssertNil(kept?.parentID)
        XCTAssertEqual(kept?.position, 4, "after Home's four kept items")
        XCTAssertEqual(state.easelItems[drawing]?.easelID, whiteboard)
        XCTAssertEqual(bytes(of: drawingFile), library.pictureBytes)
        XCTAssertEqual(sidebarRows(), [library.maps, library.trip, library.ferry, library.bread, library.weather])
    }

    /// An easel cannot leave its profile, where its pictures are, so a folder moved to another profile leaves the
    /// easel it held where the folder was, and the move is offered and made as for any folder.
    func testMovingAFolderToAnotherProfileLeavesItsEaselBehind() throws {
        let library = try makeLibrary()
        let personal = ProfileID(), den = SpaceID()
        try browser.tryPerform([.createProfile(id: personal, name: "Personal", firstSpaceID: den, firstSpaceName: "Den")])
        profileIDs.insert(personal.rawValue)
        browser.confirmationHandler = { $0.kind == .crossProfileMove }
        let destination = Location(.kept(den))

        guard case .success(let notice) = window.validateMove([library.trip], to: destination) else {
            return XCTFail("a drag of the folder to the other profile's space is accepted")
        }
        XCTAssertEqual(notice?.targetProfileID, personal, "with the notice that it changes profile")
        XCTAssertTrue(window.moveNodes([library.trip], to: destination, takeSelection: false))

        XCTAssertEqual(state.nodes[library.trip]?.container, .kept(den))
        XCTAssertEqual(state.nodes[library.ferry]?.container, .kept(den))
        XCTAssertEqual(state.nodes[library.ferry]?.parentID, library.trip)
        let sketch = state.nodes[library.sketch]
        XCTAssertEqual(sketch?.kind, .easel)
        XCTAssertEqual(sketch?.container, .kept(library.home))
        XCTAssertNil(sketch?.parentID)
        XCTAssertEqual(sketch?.position, 2, "where the folder was: after Trail maps and the Moodboard")
        XCTAssertEqual(state.easelItems[library.sketchPicture]?.easelID, library.sketch)
        XCTAssertEqual(bytes(of: library.sketchFile), library.pictureBytes)
    }

}
