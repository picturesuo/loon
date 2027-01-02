// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonCoreTestSupport
import Darwin
import WebKit
import XCTest
@testable import LoonBrowser

/// How the interface keeps up with a large library. The sidebar, the command bar and the address
/// field's suggestions follow the store exactly through moves, space switches and edits, in two
/// windows at once. With LOON_BENCHMARK_OUT set, the benchmarks also time space switches, command
/// bar and suggestion lookups and moves on synthetic libraries of up to ten thousand items, hidden,
/// and write every sample there as JSON.
@MainActor
final class ResponsivenessTests: ShellTestCase {
    // MARK: Fixtures

    /// A synthetic library: two spaces of the window's profile, Alpha and Beta, each holding
    /// `folders` folders with two subfolders apiece, `tabsPerFolder` kept tabs in every folder and
    /// subfolder, and `temporaryTabs` open tabs; ten favorites; and `unrelated` items in a second
    /// profile that the window never shows.
    struct Shape {
        var name: String
        var folders: Int
        var tabsPerFolder: Int
        var temporaryTabs: Int
        var unrelated: Int

        var nodesPerSpace: Int { folders * 3 * (1 + tabsPerFolder) + temporaryTabs }
    }

    struct Library {
        var alpha: SpaceID
        var beta: SpaceID
        var other: ProfileID
        /// Each space's top folders, their subfolders, its kept tabs and its open tabs, in creation order.
        var folders: [SpaceID: [NodeID]] = [:]
        var subfolders: [SpaceID: [NodeID]] = [:]
        var keptTabs: [SpaceID: [NodeID]] = [:]
        var openTabs: [SpaceID: [NodeID]] = [:]
    }

    func makeLibrary(_ shape: Shape) throws -> Library { try Self.makeLibrary(shape, in: self) }

    /// Builds `shape` in `test`'s browser for its window's profile. FlowBenchmarkTests times commands on it too.
    static func makeLibrary(_ shape: Shape, in test: ShellTestCase) throws -> Library {
        let browser = test.browser!, server = test.server!
        let profile = test.window.profileID
        let alpha = SpaceID(), beta = SpaceID(), other = ProfileID(), elsewhere = SpaceID()
        var library = Library(alpha: alpha, beta: beta, other: other)
        try browser.tryPerform([
            .createSpace(id: alpha, profileID: profile, name: "Alpha"),
            .createSpace(id: beta, profileID: profile, name: "Beta"),
            .createProfile(id: other, name: "Other", firstSpaceID: elsewhere, firstSpaceName: "Elsewhere"),
        ] + (0..<10).map { .openTab(url: server.url("/page/favorite-\($0)"), title: "Favorite \($0)",
                                    at: Location(.favorites(profile))) })
        test.profileIDs.insert(other.rawValue)
        for (space, name) in [(alpha, "Alpha"), (beta, "Beta")] {
            // One bulk append, as an Arc import adds a large library: a single insert walks every item already there.
            var nodes: [NewNode] = []
            var number = 0
            func addTabs(to folder: NodeID) {
                for _ in 0..<shape.tabsPerFolder {
                    let id = NodeID()
                    nodes.append(NewNode(id: id, .tab(url: server.url("/page/\(name.lowercased())-\(number)"),
                                                      title: "\(name) tab \(String(format: "%04d", number))"),
                                         at: Location(.kept(profile), parent: folder)))
                    library.keptTabs[space, default: []].append(id)
                    number += 1
                }
            }
            for index in 0..<shape.folders {
                let folder = NodeID()
                nodes.append(NewNode(id: folder, .folder(title: "\(name) folder \(index)"), at: Location(.kept(profile))))
                library.folders[space, default: []].append(folder)
                addTabs(to: folder)
                for sub in 0..<2 {
                    let subfolder = NodeID()
                    nodes.append(NewNode(id: subfolder, .folder(title: "\(name) folder \(index).\(sub)"),
                                         at: Location(.kept(profile), parent: folder)))
                    library.subfolders[space, default: []].append(subfolder)
                    addTabs(to: subfolder)
                }
            }
            for index in 0..<shape.temporaryTabs {
                let id = NodeID()
                nodes.append(NewNode(id: id, .tab(url: server.url("/page/\(name.lowercased())-open-\(index)"),
                                                  title: "\(name) open \(index)"), at: Location(.temporary(space))))
                library.openTabs[space, default: []].append(id)
            }
            try browser.tryPerform([.appendNodes(nodes)])
        }
        var unrelated: [NewNode] = []
        var folder = NodeID()
        for index in 0..<shape.unrelated {
            if index % 21 == 0 {
                folder = NodeID()
                unrelated.append(NewNode(id: folder, .folder(title: "Other folder \(index / 21)"), at: Location(.kept(other))))
            } else {
                unrelated.append(NewNode(.tab(url: server.url("/page/other-\(index)"), title: "Other tab \(index)"),
                                         at: Location(.kept(other), parent: folder)))
            }
        }
        if !unrelated.isEmpty { try browser.tryPerform([.appendNodes(unrelated)]) }
        return library
    }

    // MARK: Rows

    /// One sidebar row: a section's place, a node at a depth, or a favorite's tile (as a row of its section).
    struct Row: Equatable, CustomStringConvertible {
        var id: String
        var depth: Int
        var selected = false
        var description: String { "\(String(repeating: "  ", count: max(depth, 0)))\(id)\(selected ? " *" : "")" }
    }

    /// The rows a window should show, worked out from the store alone.
    /// Siblings in the order their rows show: a one-space folder after every shared row.
    func rowOrder(_ nodes: [Node], in state: BrowserState) -> [Node] {
        nodes.filter { state.folderSpaces[$0.id] == nil } + nodes.filter { state.folderSpaces[$0.id] != nil }
    }

    func expectedRows(in controller: BrowserWindowController) -> [Row] {
        let state = browser.state
        var rows: [Row] = []
        let sections: [(SidebarItem.Section, Container)] = [
            (.favorites, .favorites(controller.profileID)), (.kept, .kept(controller.profileID)),
            (.temporary, .temporary(controller.spaceID)),
        ]
        for (section, container) in sections {
            rows.append(Row(id: "section \(section.rawValue)", depth: -1))
            func walk(_ parent: NodeID?, depth: Int) {
                for node in rowOrder(state.children(of: container, parent: parent), in: state) {
                    // A one-space folder shows, with everything in it, only in its space.
                    if let only = state.folderSpaces[node.id], only != controller.spaceID { continue }
                    rows.append(Row(id: node.id.description, depth: depth, selected: node.id == controller.selectedNodeID))
                    if node.kind == .folder, node.isExpanded { walk(node.id, depth: depth + 1) }
                }
            }
            walk(nil, depth: 0)
        }
        return rows
    }

    /// The rows a window's outline shows.
    func shownRows(in controller: BrowserWindowController) -> [Row] {
        let outline = controller.sidebar.outlineView
        let tiles = [Row(id: "section favorites", depth: -1)]
            + controller.sidebar.favoritesGrid.tiles.map { Row(id: $0.nodeID.description, depth: 0, selected: $0.isSelected) }
        return tiles + (0..<outline.numberOfRows).map { row in
            let depth = outline.level(forRow: row) - 1
            switch (outline.item(atRow: row) as? SidebarItem)?.kind {
            case .section(let section): return Row(id: "section \(section.rawValue)", depth: depth)
            case .node(let id): return Row(id: id.description, depth: depth, selected: outline.selectedRow == row)
            case nil: return Row(id: "not a sidebar item", depth: depth)
            }
        }
    }

    /// The tabs and apps keyboard tab commands walk, worked out from the store alone: favorites, the kept
    /// tree inside open folders, then the open tabs.
    func expectedLeafOrder(in controller: BrowserWindowController) -> [NodeID] {
        let state = browser.state
        var result = state.children(of: .favorites(controller.profileID)).map(\.id)
        func walk(_ parent: NodeID?) {
            for node in rowOrder(state.children(of: .kept(controller.profileID), parent: parent), in: state) {
                if let only = state.folderSpaces[node.id], only != controller.spaceID { continue }
                if node.kind != .folder { result.append(node.id) } else if node.isExpanded { walk(node.id) }
            }
        }
        walk(nil)
        return result + state.children(of: .temporary(controller.spaceID)).map(\.id)
    }

    func assertRowsFollowTheStore(_ step: String, in controllers: [BrowserWindowController],
                                  file: StaticString = #filePath, line: UInt = #line) {
        for (index, controller) in controllers.enumerated() {
            XCTAssertEqual(controller.leafOrder, expectedLeafOrder(in: controller),
                           "window \(index + 1)'s tab order after \(step)", file: file, line: line)
            let shown = shownRows(in: controller), expected = expectedRows(in: controller)
            XCTAssertEqual(shown, expected, "window \(index + 1) after \(step): shown\n\(shown.map(\.description).joined(separator: "\n"))\nexpected\n\(expected.map(\.description).joined(separator: "\n"))",
                           file: file, line: line)
        }
    }

    /// Every node's place in the store, for comparing a library before and after a relaunch.
    func tree() -> [String] {
        browser.state.nodes.values.map {
            "\($0.id) \($0.container) \($0.parentID?.description ?? "-") \($0.position) \($0.isExpanded) \($0.title)"
        }.sorted()
    }

    // MARK: Keys

    /// A key press delivered to the window the way AppKit delivers it to the first responder.
    func press(_ characters: String, keyCode: UInt16 = 0, in target: BrowserWindowController? = nil,
               file: StaticString = #filePath, line: UInt = #line) throws {
        let nsWindow = try XCTUnwrap((target ?? window).window, file: file, line: line)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false,
                                                   keyCode: keyCode), file: file, line: line)
        nsWindow.sendEvent(event)
    }

    func backspace() throws { try press("\u{7f}", keyCode: 51) }
    func escapeKey() throws { try press("\u{1b}", keyCode: 53) }
    func arrowDown() throws { try press(String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), keyCode: 125) }

    func openCommandBar(in target: BrowserWindowController? = nil) throws {
        try performMenu("File", "Search Tabs and Spaces…", in: target)
        XCTAssertTrue(try XCTUnwrap((target ?? window).commandBar).isOpen)
    }

    /// What the command bar should list for a typed `query` in the window's profile now: the items of the
    /// library as it is at this moment, grouped and ranked by `CommandBarSearch` (`CommandBarSearchTests` owns
    /// that order). What these tests check is that the open bar shows the list for the current text and
    /// library, with nothing left from an earlier one.
    func expectedResults(_ query: String) -> [String] {
        let entries = CommandBarSearch.entries(in: browser.state, profile: window.profileID, currentSpace: window.spaceID,
                                               commands: window.launcherCommands)
        // The bar's five rows hold the typed text's own row, so it is counted here too before it is left out.
        let action = CommandBarSearch.action(for: query, input: window.context.addressInput)
        return CommandBarSearch.typedRows(entries, query: query, site: nil, action: action,
                                          shown: window.selectedTab?.nodeID) { _ in false }
            .filter(\.kind.isListedItem).map(\.title)
    }

    func expectedSuggestions(_ query: String) -> [String] {
        CommandBarSearch.addressSuggestions(in: browser.state, profile: window.profileID, currentSpace: window.spaceID,
                                            query: query).map(\.title)
    }

    /// The command bar's entries in order, each as its target and where it lives.
    func entryOrder() -> [String] {
        CommandBarSearch.entries(in: browser.state, profile: window.profileID, currentSpace: window.spaceID).map { entry in
            switch entry.target {
            case .space(let id): "space \(id)"
            case .node(let id): "\(id) \(entry.location)"
            case .action: "action"
            case .command(let command): "command \(command)"
            case .page(let url): "page \(url)"
            }
        }
    }

    /// The same, worked out the plain way: the store asked for the children of every folder in turn.
    func referenceEntryOrder() -> [String] {
        let state = browser.state, profile = window.profileID, current = window.spaceID
        let spaces = state.spaces(in: profile)
        var result = spaces.map { "space \($0.id)" }
        result += state.children(of: .favorites(profile)).map { "\($0.id) Favorites" }
        func walk(_ parent: NodeID?, path: [String]) {
            for node in state.children(of: .kept(profile), parent: parent) {
                result.append("\(node.id) \(path.joined(separator: " › "))")
                if node.kind == .folder { walk(node.id, path: path + [node.title]) }
            }
        }
        walk(nil, path: [])
        for space in spaces.sorted(by: { ($0.id == current ? 0 : 1, $0.position) < ($1.id == current ? 0 : 1, $1.position) }) {
            result += state.children(of: .temporary(space.id)).map { "\($0.id) \(space.name)" }
        }
        return result
    }

    // MARK: The views follow the store

    func testSidebarRowsFollowTheStoreThroughMovesSwitchesAndCollapses() async throws {
        let library = try makeLibrary(Shape(name: "check", folders: 3, tabsPerFolder: 2, temporaryTabs: 3, unrelated: 40))
        let alpha = library.alpha, beta = library.beta
        window.show(space: alpha)
        let second = browser.openWindow(space: beta)
        let both = [window!, second]
        assertRowsFollowTheStore("opening a second window", in: both)

        let page = library.keptTabs[alpha]![0]
        window.select(node: page)
        let tab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(tab)
        let webView = try XCTUnwrap(tab.webView)
        let navigations = tab.committedNavigationCount
        assertRowsFollowTheStore("selecting a kept tab", in: both)

        let folders = library.folders[alpha]!, subfolders = library.subfolders[alpha]!
        XCTAssertTrue(window.moveNodes([library.keptTabs[alpha]![1]], to: Location(.kept(window.profileID), parent: subfolders[3]),
                                       takeSelection: false))
        assertRowsFollowTheStore("moving a tab into another folder's subfolder", in: both)
        XCTAssertTrue(window.moveNodes([folders[2]], to: Location(.kept(window.profileID), parent: folders[0], index: 0), takeSelection: false))
        assertRowsFollowTheStore("nesting a folder in another", in: both)
        XCTAssertTrue(window.moveNodes([page], to: Location(.kept(window.profileID), parent: subfolders[1]), takeSelection: false))
        assertRowsFollowTheStore("moving the shown page into a subfolder", in: both)
        window.setFolder(folders[0], expanded: false)
        assertRowsFollowTheStore("collapsing the folder holding the shown page", in: both)
        window.setFolder(folders[0], expanded: true)
        assertRowsFollowTheStore("expanding it again", in: both)

        XCTAssertTrue(window.moveNodes([library.keptTabs[alpha]![3]], to: Location(.kept(window.profileID), index: 0), takeSelection: false))
        assertRowsFollowTheStore("moving a kept tab to the top of the list both windows show", in: both)
        XCTAssertTrue(window.moveNodes([library.openTabs[alpha]![2]], to: Location(.temporary(alpha), index: 0), takeSelection: false))
        assertRowsFollowTheStore("reordering open tabs", in: both)
        XCTAssertTrue(second.moveNodes([library.folders[beta]![0]], to: Location(.kept(window.profileID)), takeSelection: false))
        assertRowsFollowTheStore("moving a folder from the other window", in: both)
        window.rename(folders[1], to: "Renamed")
        assertRowsFollowTheStore("renaming a folder", in: both)

        // A change made without a redraw shows at the window's next redraw.
        browser.perform([.deleteNode(library.openTabs[alpha]![0])], in: nil, refresh: false)
        window.select(node: library.openTabs[alpha]![1])
        assertRowsFollowTheStore("a silent delete, then selecting a tab", in: [window])
        browser.refreshWindows()
        assertRowsFollowTheStore("the next redraw", in: both)

        window.show(space: beta)
        second.show(space: alpha)
        assertRowsFollowTheStore("swapping the windows' spaces", in: both)
        for index in 0..<10 { window.show(space: index % 2 == 0 ? alpha : beta) }
        assertRowsFollowTheStore("ten quick switches", in: both)

        XCTAssertTrue(tab.webView === webView, "the moved page kept its web view")
        XCTAssertEqual(tab.committedNavigationCount, navigations, "the moved page did not reload")

        let before = tree()
        try relaunch()
        XCTAssertEqual(tree(), before, "the library reads back the same after a relaunch")
        window.show(space: alpha)
        assertRowsFollowTheStore("a relaunch", in: [window])
    }

    /// Intent: "Make a 10,000-item library as quick as a small one" (fix 4 of the owner's smoothness review). The spaces
    /// of a profile share its kept rows, so a switch between them keeps those rows, makes only the space's own, and
    /// paints every row in the new space's color; a switch to another profile's space makes its rows anew.
    func testASwitchBetweenSpacesOfOneProfileKeepsTheirKeptRowsInTheNewColor() throws {
        let library = try makeLibrary(Shape(name: "colors", folders: 3, tabsPerFolder: 2, temporaryTabs: 3, unrelated: 40))
        let alpha = library.alpha, beta = library.beta
        let colors = [alpha: RGBAColor(red: 0.89, green: 0.45, blue: 0.2), beta: RGBAColor(red: 0.17, green: 0.62, blue: 0.56)]
        for (space, accent) in colors {
            var settings = try XCTUnwrap(browser.state.spaces[space]).settings
            settings.accent = accent
            try browser.tryPerform([.updateSpaceSettings(space, settings)])
        }
        // Beta's first folder shows only in Beta.
        try browser.tryPerform([.setFolderSpace(library.folders[beta]![0], beta)])
        window.show(space: alpha)
        let outline = window.sidebar.outlineView
        func assertPainted(_ space: SpaceID, _ step: String) {
            var painted = 0
            outline.enumerateAvailableRowViews { view, _ in
                guard let view = view as? TabRowView else { return }
                XCTAssertEqual(view.accent, NSColor(colors[space]!), "\(step): a row in the space's color")
                painted += 1
            }
            XCTAssertGreaterThan(painted, 0, step)
        }
        let reloads = outline.reloadDataCount
        for (space, step) in [(beta, "switching to Beta"), (alpha, "switching back to Alpha")] {
            window.show(space: space)
            XCTAssertEqual(outline.reloadDataCount, reloads, "\(step) keeps the kept rows")
            assertRowsFollowTheStore(step, in: [window])
            assertPainted(space, step)
        }
        window.show(space: try XCTUnwrap(browser.state.spaces.values.first { $0.profileID == library.other }).id)
        XCTAssertGreaterThan(outline.reloadDataCount, reloads, "another profile's rows are made anew")
        assertRowsFollowTheStore("switching to another profile", in: [window])
    }

    /// Intent: "Make a 10,000-item library as quick as a small one" (fix 4 of the owner's smoothness review), where a
    /// launcher letter made every row's cell again. Rule: a letter typed or deleted configures the cells already made,
    /// making new ones only for rows the list did not have, and the list then draws what a full reload draws.
    func testALetterInTheLauncherKeepsItsRowsCells() throws {
        _ = try makeLibrary(Shape(name: "letters", folders: 3, tabsPerFolder: 4, temporaryTabs: 6, unrelated: 0))
        try openCommandBar()
        let bar = try XCTUnwrap(window.commandBar), table = bar.overlay.table
        func drawn() -> [String] {
            (0..<table.numberOfRows).map { row in
                let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? CommandBarCell
                return [cell?.titleLabel.stringValue, cell?.suffixLabel.stringValue, cell?.cueLabel.stringValue,
                        cell?.isSelectedRow.description].map { $0 ?? "-" }.joined(separator: " | ")
            }
        }
        try press("t", keyCode: 17)
        _ = drawn()
        var steps = 0
        for (character, code) in [("a", 0), ("b", 11), ("\u{7f}", 51), ("\u{7f}", 51), ("\u{7f}", 51), ("2", 19)] as [(String, UInt16)] {
            let made = CommandBarCell.made, rows = table.numberOfRows
            try press(character, keyCode: code)
            let text = bar.overlay.field.stringValue
            XCTAssertLessThanOrEqual(CommandBarCell.made - made, max(0, table.numberOfRows - rows), "after “\(text)”: cells made only for added rows")
            let shown = drawn()
            if rows > 0, table.numberOfRows > 0 { steps += 1 }
            bar.reloadAllRows()
            XCTAssertEqual(shown, drawn(), "after “\(text)”: what a full reload draws")
        }
        XCTAssertGreaterThan(steps, 3, "letters typed over a list")
    }

    /// Intent: as above. A rebuild makes again only the groups of rows the commits since the last one placed otherwise.
    /// Rule: whatever the commits, space switches, one-space folders, hidden kept items and split changes, the rows a
    /// rebuild makes from what changed are the rows made anew from the whole library, and, with no split or hidden kept
    /// items, the outline shows the store's rows. Checked on seeded random library commands mixed with those steps,
    /// after every step.
    func testRowsMadeFromWhatChangedAreTheRowsMadeAnew() throws {
        let library = try makeLibrary(Shape(name: "changes", folders: 4, tabsPerFolder: 3, temporaryTabs: 6, unrelated: 20))
        SidebarViewController.checksStructure = true
        defer { SidebarViewController.checksStructure = false }
        let sidebar = window.sidebar
        let spaces = [library.alpha, library.beta]
        window.show(space: library.alpha)
        var rng = SeededGenerator(seed: 1079)
        let updates = sidebar.structureUpdates
        for step in 0..<500 {
            let state = browser.state
            let tabs = state.children(of: .temporary(window.spaceID)).filter { $0.kind.isPage }.map(\.id)
            var what: String
            switch Int.random(in: 0..<20, using: &rng) {
            case 0, 1:
                let space = spaces[Int.random(in: 0..<2, using: &rng)]
                what = "show \(space)"
                window.show(space: space)
            case 2:
                let folders = state.children(of: .kept(window.profileID)).filter { $0.kind == .folder }
                guard let folder = folders.randomElement(using: &rng) else { continue }
                let space = [nil, library.alpha, library.beta][Int.random(in: 0..<3, using: &rng)]
                what = "keep \(folder.id) to \(String(describing: space))"
                _ = try? browser.tryPerform([.setFolderSpace(folder.id, space)])
            case 3:
                what = "hide kept items"
                _ = try? browser.tryPerform([.setHidesKeptItems(!state.sidebar.hidesKeptItems)])
            case 4, 5:
                guard let page = tabs.randomElement(using: &rng) else { continue }
                what = "split with \(page)"
                if window.selectedNodeID.map({ tabs.contains($0) }) != true, let first = tabs.first { window.select(node: first) }
                window.openSplitView(with: page)
            case 6:
                guard let split = state.splitViews[window.spaceID] else { continue }
                if Bool.random(using: &rng), let page = split.members.randomElement(using: &rng) {
                    what = "take \(page) out of the split"
                    window.removeFromSplitView(page)
                } else {
                    what = "close the split"
                    window.closeSplitView()
                }
            default:
                let command = randomCommand(in: state, using: &rng)
                switch command {
                case .deleteProfile, .deleteSpace, .selectProfile, .selectSpace: continue
                default: break
                }
                what = "\(command)"
                _ = try? browser.tryPerform([command])
            }
            XCTAssertEqual(sidebar.structureMismatches, [], "step \(step): \(what)")
            guard sidebar.structureMismatches.isEmpty else { break }
            // `expectedRows` lists a split's pages and hidden kept items one row each, as the outline does not.
            if sidebar.splitRow == nil, !browser.state.sidebar.hidesKeptItems {
                assertRowsFollowTheStore("step \(step): \(what)", in: [window])
            }
        }
        XCTAssertGreaterThan(sidebar.structureUpdates - updates, 100, "rebuilds that made only what changed")
    }

    /// Intent: as above, and the finding that adding a third or fourth pane remade every row. A split's pages are one row,
    /// so adding or taking out a page remakes that row only, and closing the split gives each page its own row again.
    func testASplitChangeRemakesOnlyTheSplitsRow() throws {
        // More rows than the sidebar shows: a list made shorter than its view is made anew, which lets its rows go.
        let library = try makeLibrary(Shape(name: "split", folders: 12, tabsPerFolder: 3, temporaryTabs: 5, unrelated: 0))
        let pages = Array(try XCTUnwrap(library.openTabs[library.alpha]).prefix(4))
        // Room for four pages: a split too narrow to show them puts a notice over the list, which then shows less.
        window.window?.setContentSize(NSSize(width: 1400, height: 900))
        window.show(space: library.alpha)
        window.select(node: pages[0])
        let sidebar = window.sidebar, outline = sidebar.outlineView
        let reloads = outline.reloadDataCount
        func assertSplitRow(_ members: [NodeID], _ step: String) throws {
            XCTAssertEqual(outline.reloadDataCount, reloads, "\(step) keeps the other rows")
            let row = sidebar.row(of: members[0])
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SplitRowCellView, step)
            for id in members {
                XCTAssertEqual(sidebar.row(of: id), row, "\(step): each page is on the split's row")
                XCTAssertEqual(cell.half(for: id)?.nodeID, id, "\(step): the row shows each page")
            }
            let favorites = browser.state.children(of: .favorites(window.profileID)).count
            XCTAssertEqual(outline.numberOfRows, expectedRows(in: window).count - 1 - favorites - (members.count - 1),
                           "\(step): one row for the split's pages")
        }
        window.openSplitView(with: pages[1])
        try assertSplitRow(try XCTUnwrap(sidebar.splitRow?.members), "opening a split")
        for (page, step) in [(pages[2], "adding a third page"), (pages[3], "adding a fourth page")] {
            window.openSplitView(with: page)
            try assertSplitRow(try XCTUnwrap(sidebar.splitRow?.members), step)
        }
        XCTAssertEqual(Set(try XCTUnwrap(sidebar.splitRow?.members)), Set(pages))
        window.removeFromSplitView(pages[3])
        try assertSplitRow(try XCTUnwrap(sidebar.splitRow?.members), "taking a page out")
        window.closeSplitView()
        XCTAssertEqual(outline.reloadDataCount, reloads, "closing the split keeps the other rows")
        XCTAssertNil(sidebar.splitRow)
        for id in pages {
            let cell = outline.view(atColumn: 0, row: sidebar.row(of: id), makeIfNecessary: true) as? NodeCellView
            XCTAssertEqual(cell?.nodeID, id, "closing the split gives each page its own row")
        }
        assertRowsFollowTheStore("closing the split", in: [window])
    }

    func testCommandBarAndSuggestionsKeepTheTypedQueryAndFollowTheStore() throws {
        let library = try makeLibrary(Shape(name: "query", folders: 4, tabsPerFolder: 5, temporaryTabs: 4, unrelated: 40))
        let alpha = library.alpha
        window.show(space: alpha)
        try openCommandBar()
        let bar = try XCTUnwrap(window.commandBar)
        var typed = ""
        for character in "tab 1" {
            try press(String(character))
            typed.append(character)
            XCTAssertEqual(bar.query, typed)
            XCTAssertEqual(bar.results.map(\.title), expectedResults(typed), "the results for “\(typed)”, none left from before")
        }
        try arrowDown()
        try arrowDown()
        let chosen = try XCTUnwrap(bar.selectedEntry)
        let renamed = library.keptTabs[alpha]![10]
        try browser.tryPerform([.setCustomTitle(renamed, "Alpha tab 1 renamed")])
        try browser.tryPerform([.openTab(url: server.url("/page/new"), title: "Beta tab 1 new",
                                         at: Location(.kept(window.profileID), parent: library.folders[library.beta]![0]))])
        try browser.tryPerform([.move([library.keptTabs[alpha]![11]], to: Location(.kept(window.profileID)))])
        try browser.tryPerform([.deleteNode(library.keptTabs[alpha]![12], discardKeptItems: true)])
        XCTAssertEqual(entryOrder(), referenceEntryOrder(), "every page and folder of the profile, in sidebar order")
        XCTAssertEqual(bar.overlay.field.stringValue, "tab 1", "the typed query stays while the library changes")
        XCTAssertEqual(bar.results.map(\.title), expectedResults("tab 1"))
        XCTAssertEqual(bar.selectedEntry?.target, chosen.target, "the selection stays on the same entry")
        try backspace()
        XCTAssertEqual(bar.results.map(\.title), expectedResults("tab "), "deleting a character widens the results")
        for character in "42" { try press(String(character)) }
        XCTAssertEqual(bar.results.map(\.title), expectedResults("tab 42"))
        try escapeKey()
        XCTAssertFalse(bar.isOpen)

        window.focusAddressField(revealingSidebar: true)
        XCTAssertTrue(window.sidebar.addressField.isEditing)
        typed = ""
        for character in "tab 2" {
            try press(String(character))
            typed.append(character)
            XCTAssertEqual(window.sidebar.suggestions.titles, expectedSuggestions(typed), "the suggestions for “\(typed)”")
        }
        try browser.tryPerform([.setCustomTitle(library.keptTabs[alpha]![2], "Alpha tab 2 renamed")])
        XCTAssertEqual(window.sidebar.addressField.stringValue, "tab 2", "the typed address stays while the library changes")
        XCTAssertEqual(window.sidebar.suggestions.titles, expectedSuggestions("tab 2"))
        XCTAssertTrue(window.sidebar.suggestions.titles.contains("Alpha tab 2 renamed"))
    }

    /// The keyboard's arrows open and close folders in the outline itself, which then tells the sidebar. The change is
    /// written through at once, but the outline is redrawn only once it has finished applying it: reloading it in the
    /// middle crashed AppKit when the folder had open subfolders, and lost the selection of a page inside a reopened
    /// folder.
    func testDisclosureInTheOutlineWritesThroughAndRedrawsOnceItIsDone() async throws {
        let library = try makeLibrary(Shape(name: "disclosure", folders: 3, tabsPerFolder: 2, temporaryTabs: 2, unrelated: 0))
        let alpha = library.alpha
        window.show(space: alpha)
        let second = browser.openWindow(space: alpha)
        let both = [window!, second]
        let folders = library.folders[alpha]!, subfolders = library.subfolders[alpha]!
        // Folder 0 holds tabs 0 and 1, subfolder 0.0 tabs 2 and 3, subfolder 0.1 tabs 4 and 5.
        window.select(node: library.keptTabs[alpha]![2])
        let outline = window.sidebar.outlineView
        let reloads = window.sidebar.reloadCount

        outline.collapseItem(window.sidebar.item(.node(folders[0])))
        XCTAssertEqual(browser.state.nodes[folders[0]]?.isExpanded, false, "the outline writes through the core at once")
        XCTAssertEqual(window.sidebar.reloadCount, reloads, "the outline is not reloaded while it is collapsing")
        await settle()
        assertRowsFollowTheStore("collapsing a folder with open subfolders", in: both)
        XCTAssertEqual(browser.state.nodes[subfolders[0]]?.isExpanded, true, "its subfolders stay open inside it")

        outline.expandItem(window.sidebar.item(.node(folders[0])))
        XCTAssertEqual(browser.state.nodes[folders[0]]?.isExpanded, true)
        await settle()
        assertRowsFollowTheStore("expanding it again: the shown page's row is selected again", in: both)
        XCTAssertEqual(outline.selectedRow, window.sidebar.row(of: library.keptTabs[alpha]![2]))

        // Option-click closes the folders inside on screen too; they keep their own state in the library.
        outline.collapseItem(window.sidebar.item(.node(folders[1])), collapseChildren: true)
        await settle()
        assertRowsFollowTheStore("collapsing a folder and its subfolders", in: both)
        XCTAssertEqual(browser.state.nodes[folders[1]]?.isExpanded, false)
        XCTAssertEqual(browser.state.nodes[subfolders[2]]?.isExpanded, true)

        // The other window's outline works the same way, and each change reaches both windows.
        second.sidebar.outlineView.collapseItem(second.sidebar.item(.node(subfolders[0])))
        await settle()
        assertRowsFollowTheStore("collapsing a subfolder in the other window", in: both)
        second.sidebar.outlineView.expandItem(second.sidebar.item(.node(folders[1])), expandChildren: true)
        await settle()
        assertRowsFollowTheStore("expanding a folder and its subfolders in the other window", in: both)
        for _ in 0..<5 {
            outline.collapseItem(window.sidebar.item(.node(folders[2])))
            outline.expandItem(window.sidebar.item(.node(folders[2])))
        }
        await settle()
        assertRowsFollowTheStore("toggling a folder quickly", in: both)
        XCTAssertEqual(browser.state.nodes[folders[2]]?.isExpanded, true)
    }


    // MARK: Benchmarks

    /// One timed action: how long the call itself took and how long until the main queue had run
    /// what it left behind, on the clock that stops while the Mac sleeps and on the one that does not.
    struct Sample {
        var sync: Double
        var settled: Double
        var wallSync: Double
        var wallSettled: Double
        var thermal: Int

        /// The Mac slept or the process was suspended during the sample.
        var interrupted: Bool { abs(wallSettled - settled) > 5 }

        var json: [String: Any] {
            ["syncMs": sync, "settledMs": settled, "wallSyncMs": wallSync, "wallSettledMs": wallSettled, "thermal": thermal]
        }
    }

    /// How much one benchmark run measures: samples per journey (after warmups), samples of each
    /// part of a journey, rounds of typing the query, and the awake time it may spend in all. Journeys
    /// run most important first; once the time is spent the rest are reported as not run.
    struct Budget {
        var warmups: Int
        var count: Int
        var parts = 10
        var rounds = 4
        var minutes: Double
    }

    struct BudgetSpent: Error { var journey: String }

    private var benchmarkShape = ""
    private var benchmarkFile: URL?
    private var benchmarkReport: [String: Any] = [:]
    private var benchmarkJourneys: [[String: Any]] = []
    private var benchmarkDeadline = SuspendingClock().now

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private func settle() async {
        for _ in 0..<2 {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { done.resume() }
            }
        }
    }

    private func sample(_ action: () throws -> Void) async rethrows -> Sample {
        let awake = SuspendingClock(), wall = ContinuousClock()
        let thermal = ProcessInfo.processInfo.thermalState.rawValue
        let awakeStart = awake.now, wallStart = wall.now
        try autoreleasepool { try action() }
        let awakeSync = awake.now, wallSync = wall.now
        await settle()
        let awakeEnd = awake.now, wallEnd = wall.now
        return Sample(sync: milliseconds(awakeSync - awakeStart), settled: milliseconds(awakeEnd - awakeStart),
                      wallSync: milliseconds(wallSync - wallStart), wallSettled: milliseconds(wallEnd - wallStart),
                      thermal: thermal)
    }

    /// Nearest-rank percentile; nil without samples.
    private func percentile(_ values: [Double], _ fraction: Double) -> Double? {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return nil }
        return sorted[min(sorted.count - 1, max(0, Int((fraction * Double(sorted.count)).rounded(.up)) - 1))]
    }

    /// Lines go to standard error, which is not buffered, so a run that is stopped still shows them.
    private func log(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    private func checkBudget(before journey: String) throws {
        guard SuspendingClock().now < benchmarkDeadline else { throw BudgetSpent(journey: journey) }
    }

    /// Rewrites the shape's JSON file with everything measured so far.
    private func writeReport() {
        guard let benchmarkFile else { return }
        var report = benchmarkReport
        report["journeys"] = benchmarkJourneys
        do {
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: benchmarkFile, options: .atomic)
        } catch {
            XCTFail("could not write \(benchmarkFile.path): \(error)")
        }
    }

    private func noteFootprint(_ key: String) {
        var footprints = benchmarkReport["footprintBytes"] as? [String: Int] ?? [:]
        footprints[key] = Self.footprint()
        benchmarkReport["footprintBytes"] = footprints
    }

    /// Keeps a journey's samples, warmups excluded and interrupted ones set apart, with how many
    /// times each window redrew per action, and writes them out at once.
    private func record(_ journey: String, _ samples: [Sample], warmups: Int, actions: Int? = nil,
                        redraws: [String: Any] = [:], notes: [String: Any] = [:]) {
        let measured = Array(samples.dropFirst(warmups))
        let kept = measured.filter { !$0.interrupted }
        let sync = kept.map(\.sync), settled = kept.map(\.settled)
        var entry: [String: Any] = [
            "journey": journey, "warmups": min(warmups, samples.count), "kept": kept.count,
            "interrupted": measured.count - kept.count,
            "syncP50Ms": percentile(sync, 0.5) ?? NSNull(), "syncP95Ms": percentile(sync, 0.95) ?? NSNull(),
            "syncMinMs": sync.min() ?? NSNull(), "syncMaxMs": sync.max() ?? NSNull(),
            "settledP50Ms": percentile(settled, 0.5) ?? NSNull(), "settledP95Ms": percentile(settled, 0.95) ?? NSNull(),
            "samples": samples.enumerated().map { index, sample in
                sample.json.merging(["warmup": index < warmups, "interrupted": sample.interrupted]) { $1 }
            },
        ]
        if let actions { entry["actionsPerSample"] = actions }
        if !redraws.isEmpty { entry["redrawsPerAction"] = redraws }
        for (key, value) in notes { entry[key] = value }
        benchmarkJourneys.append(entry)
        writeReport()
        log(String(format: "benchmark %@ %@: sync p50 %.2f p95 %.2f max %.2f ms, settled p50 %.2f ms (kept %d, interrupted %d)",
                   benchmarkShape, journey, percentile(sync, 0.5) ?? -1, percentile(sync, 0.95) ?? -1, sync.max() ?? -1,
                   percentile(settled, 0.5) ?? -1, kept.count, measured.count - kept.count))
    }

    /// Redraw counters of the given windows, to count what one action redraws.
    private func redrawCounts(_ windows: [BrowserWindowController]) -> [Int] {
        windows.flatMap { [$0.syncCount, $0.sidebar.reloadCount] }
    }

    private func redrawsPerAction(_ before: [Int], _ after: [Int], actions: Int) -> [String: Any] {
        var result: [String: Any] = [:]
        for index in 0..<(before.count / 2) {
            result["window\(index + 1).syncWithState"] = Double(after[2 * index] - before[2 * index]) / Double(actions)
            result["window\(index + 1).sidebarReload"] = Double(after[2 * index + 1] - before[2 * index + 1]) / Double(actions)
        }
        return result
    }

    /// The process's memory footprint, as Activity Monitor's Memory column counts it.
    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : -1
    }

    func testBenchmarkSmallLibrary() async throws {
        try await benchmark(Shape(name: "S", folders: 4, tabsPerFolder: 6, temporaryTabs: 16, unrelated: 0),
                            Budget(warmups: 5, count: 30, minutes: 8))
    }

    func testBenchmarkMediumLibrary() async throws {
        try await benchmark(Shape(name: "M", folders: 20, tabsPerFolder: 15, temporaryTabs: 40, unrelated: 0),
                            Budget(warmups: 5, count: 30, minutes: 15))
    }

    /// The medium library's two spaces among eight thousand items of another profile: the same rows,
    /// five times the library.
    func testBenchmarkMediumLibraryAmongUnrelatedItems() async throws {
        try await benchmark(Shape(name: "M+U", folders: 20, tabsPerFolder: 15, temporaryTabs: 40, unrelated: 8000),
                            Budget(warmups: 3, count: 20, minutes: 20))
    }

    func testBenchmarkLargeLibrary() async throws {
        try await benchmark(Shape(name: "L", folders: 100, tabsPerFolder: 15, temporaryTabs: 200, unrelated: 0),
                            Budget(warmups: 3, count: 20, minutes: 25))
    }

    private func benchmark(_ shape: Shape, _ budget: Budget) async throws {
        guard let path = ProcessInfo.processInfo.environment["LOON_BENCHMARK_OUT"], !path.isEmpty else {
            throw XCTSkip("set LOON_BENCHMARK_OUT to a folder to time the journeys on large libraries")
        }
        let directory = URL(filePath: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        benchmarkShape = shape.name
        benchmarkFile = directory.appending(path: "\(shape.name).json")
        benchmarkJourneys = []
        benchmarkReport = [
            "shape": shape.name, "nodesPerSpace": shape.nodesPerSpace, "unrelated": shape.unrelated,
            "budget": ["warmups": budget.warmups, "count": budget.count, "parts": budget.parts, "rounds": budget.rounds,
                       "awakeMinutes": budget.minutes],
            "label": ProcessInfo.processInfo.environment["LOON_BENCHMARK_LABEL"] ?? "",
            "buildConfiguration": Self.buildConfiguration, "thermalStart": ProcessInfo.processInfo.thermalState.rawValue,
        ]
        noteFootprint("start")
        let building = SuspendingClock().now
        let library = try makeLibrary(shape)
        let buildMs = milliseconds(SuspendingClock().now - building)
        benchmarkReport["fixtureBuildMs"] = buildMs
        benchmarkReport["nodes"] = browser.state.nodes.count
        noteFootprint("afterFixture")
        writeReport()
        log("benchmark \(shape.name): \(browser.state.nodes.count) nodes, \(shape.nodesPerSpace) per switched space, built in \(Int(buildMs)) ms")
        benchmarkDeadline = SuspendingClock().now.advanced(by: .seconds(budget.minutes * 60))
        do {
            try await journeys(on: library, budget)
            benchmarkReport["complete"] = true
        } catch let spent as BudgetSpent {
            benchmarkReport["complete"] = false
            benchmarkReport["budgetSpentBefore"] = spent.journey
            log("benchmark \(shape.name): the awake budget of \(budget.minutes) minutes was spent before \(spent.journey); that journey and the ones after it did not run")
        }
        noteFootprint("end")
        benchmarkReport["thermalEnd"] = ProcessInfo.processInfo.thermalState.rawValue
        writeReport()
    }

    /// The journeys, most important first: a space switch, a command bar keystroke and a move, then
    /// where those spend their time, then live pages, suggestions, more moves, repeated switches and
    /// moves with two windows.
    private func journeys(on library: Library, _ budget: Budget) async throws {
        let alpha = library.alpha, beta = library.beta
        let spaces = [alpha, beta]
        func other(_ space: SpaceID) -> SpaceID { space == alpha ? beta : alpha }
        let warmups = budget.warmups, count = budget.count
        let folders = library.folders[alpha]!, subfolders = library.subfolders[alpha]!
        var pages: [BrowserTab] = []
        func series(_ journey: String, in windows: [BrowserWindowController]? = nil, warmups: Int, count: Int,
                    notes: [String: Any] = [:], _ action: () throws -> Void) async throws {
            try checkBudget(before: journey)
            let counted = windows ?? [window]
            let before = redrawCounts(counted)
            var samples: [Sample] = []
            for _ in 0..<(warmups + count) { samples.append(try await sample(action)) }
            record(journey, samples, warmups: warmups,
                   redraws: redrawsPerAction(before, redrawCounts(counted), actions: warmups + count), notes: notes)
        }
        func move(_ id: NodeID, between destinations: [Location]) -> () throws -> Void {
            var next = 0
            return {
                XCTAssertTrue(self.window.moveNodes([id], to: destinations[next % 2], takeSelection: false))
                next += 1
            }
        }
        let betweenFolders = [Location(.kept(window.profileID), parent: subfolders.last!), Location(.kept(window.profileID), parent: folders[0])]
        let query = "tab 42"

        // J1: switching between the two spaces with nothing selected in either.
        window.show(space: alpha)
        try await series("J1a.switch.noSelection", warmups: warmups, count: count) {
            window.show(space: other(window.spaceID))
        }
        assertRowsFollowTheStore("switching back and forth", in: [window])

        // J2: the command bar, opened and typed into through key events.
        try checkBudget(before: "J2.commandBar.keystroke")
        window.show(space: alpha)
        // J1 left the window showing no tab, so it has opened its launcher by itself (`offerLauncherIfEmpty`).
        // Closed first, each round opens the bar instead of closing the offered one and typing into nothing.
        window.offerLauncherIfEmpty()
        window.commandBar?.close(restoringFocus: true)
        var opens: [Sample] = [], keystrokes: [Sample] = []
        for round in 0..<(2 + budget.rounds) {
            let open = try await sample { try openCommandBar() }
            var typed: [Sample] = []
            for character in query { typed.append(try await sample { try press(String(character)) }) }
            XCTAssertEqual(window.commandBar?.results.map(\.title), expectedResults(query))
            try escapeKey()
            opens.append(open)
            if round >= 2 { keystrokes += typed }
        }
        record("J2.commandBar.keystroke", keystrokes, warmups: 0, notes: ["query": query, "results": expectedResults(query).count])
        record("J2.commandBar.open", opens, warmups: 2)

        // J3: a tab moved between folders through the same path as a drag, a menu item or a key.
        try await series("J3a.move.tabBetweenFolders", warmups: warmups, count: count,
                         move(library.keptTabs[alpha]![1], between: betweenFolders))
        assertRowsFollowTheStore("moving a tab between folders", in: [window])
        // The same move through the store alone, with no window redrawn: what the library itself costs.
        var next = 0
        try await series("J3.part.storeMoveWithoutRedraw", warmups: 2, count: budget.parts) {
            try browser.tryPerform([.move([library.keptTabs[alpha]![1]], to: betweenFolders[next % 2])], refresh: false)
            next += 1
        }
        browser.refreshWindows()
        assertRowsFollowTheStore("moves made without a redraw, then a redraw", in: [window])

        // Where a switch spends its time: the window's redraw, the sidebar's, the outline's reloadData
        // alone (which asks the data source for every row), and the window's tab order (which the empty
        // space's placeholder and keyboard tab commands read).
        try await series("J1.part.syncWithState", warmups: 2, count: budget.parts) { window.syncWithState() }
        try await series("J1.part.sidebarReload", warmups: 2, count: budget.parts) { window.sidebar.reload() }
        try await series("J1.part.outlineReloadData", warmups: 2, count: budget.parts,
                         notes: ["rows": window.sidebar.outlineView.numberOfRows]) { window.sidebar.outlineView.reloadData() }
        var leaves = 0
        try await series("J1.part.leafOrder", warmups: 2, count: budget.parts) { leaves += window.leafOrder.count }
        XCTAssertGreaterThan(leaves, 0)
        window.sidebar.reload()
        assertRowsFollowTheStore("the redraws alone", in: [window])

        // Where a keystroke spends its time: building the entries, filtering them, and the bar's
        // whole update with its list.
        let state = browser.state, profile = window.profileID
        var consumed = 0
        try await series("J2.part.entries", warmups: 2, count: budget.parts) {
            consumed += CommandBarSearch.entries(in: state, profile: profile, currentSpace: alpha).count
        }
        let entries = CommandBarSearch.entries(in: state, profile: profile, currentSpace: alpha)
        try await series("J2.part.filter", warmups: 2, count: budget.parts, notes: ["entries": entries.count]) {
            consumed += CommandBarSearch.filter(entries, query: query).count
        }
        try openCommandBar()
        let bar = try XCTUnwrap(window.commandBar)
        var flip = false
        try await series("J2.part.setQuery", warmups: 2, count: budget.parts) {
            flip.toggle()
            bar.setQuery(flip ? query : "tab 4")
        }
        try escapeKey()
        XCTAssertGreaterThan(consumed, 0)

        // J1b: each space shows a loaded page; switching shows it again without reloading it.
        try checkBudget(before: "J1b.switch.livePages")
        for space in spaces {
            window.show(space: space)
            window.select(node: library.keptTabs[space]![0])
            let tab = try XCTUnwrap(window.selectedTab)
            try await waitForLoad(tab)
            pages.append(tab)
        }
        let webViews = pages.map(\.webView), navigations = pages.map(\.committedNavigationCount)
        func assertPagesKept(_ step: String) {
            for (index, page) in pages.enumerated() {
                XCTAssertTrue(page.webView === webViews[index], "\(step) kept the page's web view")
                XCTAssertEqual(page.committedNavigationCount, navigations[index], "\(step) did not reload the page")
            }
        }
        try await series("J1b.switch.livePages", warmups: warmups, count: count) {
            window.show(space: other(window.spaceID))
        }
        XCTAssertTrue(window.selectedTab === pages[spaces.firstIndex(of: window.spaceID)!])
        assertPagesKept("switching")

        // The address field's suggestions, typed into through key events.
        try checkBudget(before: "J2.suggestions.keystroke")
        window.show(space: alpha)
        keystrokes = []
        for round in 0..<(2 + budget.rounds) {
            window.focusAddressField(revealingSidebar: true)
            XCTAssertTrue(window.sidebar.addressField.isEditing)
            var typed: [Sample] = []
            for character in query { typed.append(try await sample { try press(String(character)) }) }
            XCTAssertEqual(window.sidebar.addressField.stringValue, query)
            XCTAssertEqual(window.sidebar.suggestions.titles, expectedSuggestions(query))
            window.sidebar.addressField.abandonEditing()
            window.focusShownPage()
            if round >= 2 { keystrokes += typed }
        }
        record("J2.suggestions.keystroke", keystrokes, warmups: 0)

        // More moves: a folder within the kept tree, an open tab to the other space and back, and a tab
        // between folders while a second window shows the other space.
        window.show(space: alpha)
        XCTAssertTrue(window.selectedTab === pages[0])
        try await series("J3b.move.folder", warmups: warmups, count: count,
                         move(folders[1], between: [Location(.kept(window.profileID), index: 0), Location(.kept(window.profileID), index: 1)]))
        try await series("J3c.move.tabToOtherSpace", warmups: warmups, count: count,
                         move(library.openTabs[alpha]![2], between: [Location(.temporary(beta)), Location(.temporary(alpha))]))
        assertRowsFollowTheStore("the moves", in: [window])
        // Repeated switches with no pause between them, and what they leave in memory.
        try checkBudget(before: "J1.rapid.20switches")
        noteFootprint("before20Switches")
        let rapid = await sample { for _ in 0..<20 { window.show(space: other(window.spaceID)) } }
        noteFootprint("after20Switches")
        record("J1.rapid.20switches", [rapid], warmups: 0, actions: 20)
        assertRowsFollowTheStore("twenty quick switches", in: [window])
        XCTAssertTrue(window.selectedTab === pages[spaces.firstIndex(of: window.spaceID)!])

        try checkBudget(before: "J3d.move.tabBetweenFolders.twoWindows")
        let second = browser.openWindow(space: beta)
        try await series("J3d.move.tabBetweenFolders.twoWindows", in: [window, second], warmups: warmups, count: count,
                         move(library.keptTabs[alpha]![1], between: betweenFolders))
        assertRowsFollowTheStore("the moves with two windows", in: [window, second])
        assertPagesKept("moving")
        second.close()

        // J1c: J1b between two spaces with colors of their own under Tinted Glass, which the switch fades between.
        // Last, so the journeys above keep the look they were first timed with.
        try checkBudget(before: "J1c.switch.colors")
        browser.setSidebarGlass(.tinted, in: window)
        for (space, accent) in zip(spaces, [RGBAColor(red: 0.89, green: 0.45, blue: 0.2), RGBAColor(red: 0.17, green: 0.62, blue: 0.56)]) {
            var settings = try XCTUnwrap(browser.state.spaces[space]).settings
            settings.accent = accent
            try browser.tryPerform([.updateSpaceSettings(space, settings)])
        }
        try await series("J1c.switch.colors", warmups: warmups, count: count) {
            window.show(space: other(window.spaceID))
        }
        assertPagesKept("switching colors")

    }

    #if DEBUG
    private static let buildConfiguration = "debug"
    #else
    private static let buildConfiguration = "release"
    #endif

    // MARK: Work per event

    /// How many times each traced interval ended while `action` ran.
    private func counting(_ action: () throws -> Void) rethrows -> [String: Int] {
        var counts: [String: Int] = [:]
        FlowTrace.sink = { event in if event.kind == .end { counts[event.name, default: 0] += 1 } }
        defer { FlowTrace.sink = nil }
        try action()
        return counts
    }

    // Goal: remove repeated work per event. The screen hears only of a real selection change, icon files are pruned
    // only when a row leaves or moves to another site, and the sidebar works out its chrome only when what it is
    // drawn from changes.
    func testAnEventRepeatsNoWorkItsChangeDoesNotNeed() throws {
        let space = window.spaceID
        let first = NodeID(), second = NodeID(), third = NodeID()
        let alder = try XCTUnwrap(URL(string: "https://alder.invalid/grove"))
        try browser.tryPerform([.openTab(id: first, url: alder, title: "Alder", at: Location(.kept(window.profileID))),
                                .openTab(id: second, url: server.url("/page/second"), title: "Second",
                                         at: Location(.kept(window.profileID))),
                                .openTab(id: third, url: server.url("/page/third"), title: "Third",
                                         at: Location(.kept(window.profileID)))])
        window.select(node: first)
        // Another window on the space moves its selection, so selecting the page this window shows sets it again.
        let elsewhere = browser.openWindow(space: space)
        elsewhere.select(node: second)

        let again = counting { window.select(node: first, activate: false) }
        XCTAssertEqual(again["ShowPages", default: 0], 1, "the window shows its page again: \(again)")
        XCTAssertEqual(again["ScreenChange", default: 0], 0, "with the same page on screen: \(again)")
        let other = counting { window.select(node: third) }
        XCTAssertEqual(other["ScreenChange", default: 0], 1, "selecting another page: \(other)")
        elsewhere.close()

        let retitle = try counting { try browser.tryPerform([.updatePage(first, url: alder, title: "Alder grove")]) }
        XCTAssertEqual(retitle["IconPrune", default: 0], 0, "a title change: \(retitle)")
        let moved = try counting {
            try browser.tryPerform([.updatePage(first, url: try XCTUnwrap(URL(string: "https://birch.invalid/")), title: "Birch")])
        }
        XCTAssertEqual(moved["IconPrune", default: 0], 1, "a page moved to another site: \(moved)")

        let plain = try counting { try browser.tryPerform([.setCustomTitle(third, "Renamed")]) }
        XCTAssertEqual(plain["SidebarChrome", default: 0], 0, "a command that leaves the look alone: \(plain)")
        var settings = try XCTUnwrap(browser.state.spaces[space]?.settings)
        settings.accent = RGBAColor(red: 0.85, green: 0.35, blue: 0.2)
        let accent = try counting { try browser.tryPerform([.updateSpaceSettings(space, settings)]) }
        XCTAssertEqual(accent["SidebarChrome", default: 0], 1, "a new accent: \(accent)")
        XCTAssertEqual(window.sidebar.accent, NSColor(settings.accent), "the sidebar takes the new accent")
    }

    // Goal: a new window opens without a freeze. With 5,010 items its sidebar was made twice and its divider laid out
    // on each resize of the window's own setup. Opening one on a space whose page another window shows draws it once,
    // with the store's rows and nothing selected.
    func testANewWindowIsDrawnOnce() throws {
        let library = try makeLibrary(Shape(name: "small", folders: 2, tabsPerFolder: 3, temporaryTabs: 5, unrelated: 0))
        window.show(space: library.alpha)
        window.select(node: try XCTUnwrap(library.openTabs[library.alpha]?.first))
        var opened: BrowserWindowController?
        let counts = counting { opened = browser.openWindow(space: library.alpha) }
        let second = try XCTUnwrap(opened)
        XCTAssertEqual(counts["WindowSync", default: 0], 1, "the new window draws once: \(counts)")
        XCTAssertEqual(counts["SidebarReload", default: 0], 1, "and makes its rows once: \(counts)")
        XCTAssertEqual(counts["SidebarWidth", default: 0], 1, "and places its divider once: \(counts)")
        XCTAssertNil(second.selectedNodeID, "the page stays with the window that shows it")
        assertRowsFollowTheStore("opening a window", in: [window, second])
        second.close()
    }

}
