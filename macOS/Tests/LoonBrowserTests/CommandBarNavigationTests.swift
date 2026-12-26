// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The command bar's open-or-search row driven hidden with real key events through the window, the
/// field editor and the results list. The search provider is the fixture server, so a search is
/// observed as the request it makes.
extension CommandBarTests {
    /// ⌘↩ the way the application routes a key equivalent: the main menu is offered it first, then the
    /// window's views, before any key-down reaches the field editor. Hidden windows are not routed to
    /// by `NSApp.sendEvent`, so the window step is called the way AppKit calls it.
    func commandReturn(file: StaticString = #filePath, line: UInt = #line) throws {
        let nsWindow = try XCTUnwrap(window.window, file: file, line: line)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: "\r",
                                                   charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36),
                                 file: file, line: line)
        XCTAssertFalse(MainMenu.make().performKeyEquivalent(with: event), "no menu item takes ⌘↩", file: file, line: line)
        _ = nsWindow.performKeyEquivalent(with: event)
    }

    /// The temporary tabs of the window's current space, top first.
    func temporaryTabs() -> [Node] { state.children(of: .temporary(window.spaceID)) }

    func addressFor(_ path: String) -> String { "127.0.0.1:\(server.port)\(path)" }

    // MARK: The row

    func testTheActionRowFollowsTheTopHitWhichStaysTheDefault() throws {
        _ = try makeLibrary()
        try open()
        XCTAssertNil(bar.action)
        XCTAssertFalse(bar.rows.contains { $0.kind.isAction }, "nothing typed adds no row for the text")

        try type("alpha")
        XCTAssertEqual(titles, ["Page alpha"])
        XCTAssertEqual(bar.rows.map(\.title), ["Page alpha", "Search the web"], "the action follows the top hit")
        XCTAssertEqual(selectedTitle(), "Page alpha", "a matching item stays the default")
        XCTAssertEqual(bar.rows.last?.rowTitle, "Search the web for “alpha”")
        try arrow(down: true)
        XCTAssertEqual(bar.selectedEntry?.kind, .searchWeb)
        try arrow(down: true)
        XCTAssertEqual(bar.selectedEntry?.kind, .searchWeb, "the selection stops at the action")

        bar.setQuery("example.com/docs")
        XCTAssertTrue(bar.results.isEmpty)
        XCTAssertEqual(bar.rows.map(\.title), ["Open address"])
        XCTAssertEqual(bar.rows.first?.rowTitle, "Open example.com/docs")
        XCTAssertEqual(bar.selectedEntry?.kind, .openAddress, "with no item matching, the action is the default")

        bar.setQuery("   ")
        XCTAssertNil(bar.action, "blanks offer no action")
        XCTAssertFalse(bar.rows.contains { $0.kind.isAction })
        XCTAssertNil(bar.selectedEntry, "and choose nothing, so Return gives a blank tab")
    }

    func testTheActionRowReadsAsAnActionWhenRendered() async throws {
        _ = try makeLibrary()
        try open()
        try type("page")
        XCTAssertEqual(bar.rows.indices.filter { bar.rows[$0].kind.isAction }, [1], "the top hit, the action, then the groups")
        try await saveScreenshot("74-command-bar-action-with-matches")
        bar.setQuery(addressFor("/page/typed"))
        try await saveScreenshot("75-command-bar-open-address")
        bar.setQuery("best swift concurrency talks")
        try await saveScreenshot("76-command-bar-search-the-web")
        let cell = try XCTUnwrap(bar.overlay.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? CommandBarCell)
        XCTAssertEqual(cell.accessibilityLabel(), "Search the web for “best swift concurrency talks”")
    }

    /// Intent: as in Arc's ⌘T bar (the approved plan to match it), the chosen row is filled with the space's
    /// accent (mixed toward black only as far as white needs, which ReadableDetailsTests measures) and its title
    /// turns white, the rest keep the label color; moving the selection moves both.
    func testTheChosenRowIsFilledWithTheAccentAndItsTitleIsWhite() throws {
        _ = try makeLibrary()
        try open()
        try type("alpha")
        let table = bar.overlay.table
        func whiteTitles() throws -> [Bool] {
            try bar.rows.indices.map { row in
                let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? CommandBarCell)
                return cell.titleLabel.textColor == .white
            }
        }
        XCTAssertEqual(bar.rows.map(\.title), ["Page alpha", "Search the web"])
        XCTAssertEqual(try whiteTitles(), [true, false], "the chosen first result is white")
        let plate = try XCTUnwrap(table.rowView(atRow: 0, makeIfNecessary: true) as? CommandBarRowView)
        XCTAssertTrue(plate.isSelected)
        // Mixing toward black scales every channel by the same factor, so the plate keeps the accent's hue.
        let fill = try XCTUnwrap(plate.accent.usingColorSpace(.sRGB)), accent = try XCTUnwrap(window.sidebar.accent.usingColorSpace(.sRGB))
        let scales = [fill.redComponent / accent.redComponent, fill.greenComponent / accent.greenComponent,
                      fill.blueComponent / accent.blueComponent]
        XCTAssertLessThanOrEqual(scales.max()! - scales.min()!, 0.01, "the plate is the space's accent, only darker: \(fill) from \(accent)")
        XCTAssertLessThanOrEqual(scales.max()!, 1.001, "never lighter than the accent")
        try arrow(down: true)
        XCTAssertEqual(try whiteTitles(), [false, true], "the white follows the selection")
    }

    // MARK: Opening an address and searching

    func testReturnOpensTheTypedAddressInANewTemporaryTab() async throws {
        let library = try makeLibrary()
        let kept = try XCTUnwrap(state.children(ofFolder: library.papers).first?.id)
        window.select(node: kept)
        let formTab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(formTab, title: "Form")
        try await js("document.getElementById('field').value = 'still here'", in: formTab)
        try browser.tryPerform([.setFolderExpanded(library.research, false)])
        let expandedBefore = state.nodes.filter { $0.value.kind == .folder }.mapValues(\.isExpanded)
        let formCount = server.count("/form")
        let before = Set(temporaryTabs().map(\.id))
        window.sidebarItem.isCollapsed = true

        try open()
        try type(addressFor("/page/typed"))
        XCTAssertTrue(bar.results.isEmpty)
        XCTAssertEqual(selectedTitle(), "Open address")
        try returnKey()

        XCTAssertFalse(bar.isOpen)
        let fresh = temporaryTabs().filter { !before.contains($0.id) }
        XCTAssertEqual(fresh.count, 1, "one new temporary tab in this space")
        let node = try XCTUnwrap(fresh.first)
        XCTAssertEqual(node.container, .temporary(library.home))
        XCTAssertEqual(node.url, server.url("/page/typed"), "the address field's resolver made it http for a local address")
        XCTAssertEqual(window.selectedNodeID, node.id)
        let tab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(tab, title: "Page typed")
        assertFocus(on: try XCTUnwrap(tab.webView))
        XCTAssertEqual(server.count("/page/typed"), 1)
        XCTAssertTrue(window.sidebarItem.isCollapsed, "the sidebar policy is unchanged: the bar does not reveal it")

        XCTAssertEqual(state.nodes.filter { $0.value.kind == .folder }.mapValues(\.isExpanded), expandedBefore,
                       "no folder was opened or closed")
        XCTAssertEqual(server.count("/form"), formCount, "the live form was not reloaded")
        XCTAssertEqual(formTab.committedNavigationCount, 1)
        let value = try await js("return document.getElementById('field').value", in: formTab) as? String
        XCTAssertEqual(value, "still here")
        XCTAssertEqual(state.nodes[kept]?.container, .kept(window.profileID))
    }

    func testReturnOnSearchTextSearchesThroughTheConfiguredProvider() async throws {
        _ = try makeLibrary()
        try open()
        try type("swift concurrency")
        XCTAssertTrue(bar.results.isEmpty)
        XCTAssertEqual(selectedTitle(), "Search the web")
        try returnKey()

        XCTAssertFalse(bar.isOpen)
        let tab = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(state.nodes[window.selectedNodeID!]?.container, .temporary(window.spaceID))
        try await waitForLoad(tab, title: "Page search")
        let request = try XCTUnwrap(server.requests.last { $0.path == "/page/search" })
        XCTAssertEqual(request.query, "q=swift%20concurrency", "the query is encoded by the address field's search")
        assertFocus(on: try XCTUnwrap(tab.webView))
    }

    func testCommandReturnActsOnTheRawInputEvenWhenItemsMatch() async throws {
        let library = try makeLibrary()
        try open()
        try type("alpha")
        XCTAssertEqual(selectedTitle(), "Page alpha")
        let before = Set(temporaryTabs().map(\.id))
        try commandReturn()

        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(temporaryTabs().filter { !before.contains($0.id) }.count, 1, "one tab was added")
        let node = try XCTUnwrap(state.nodes[window.selectedNodeID!])
        XCTAssertNotEqual(node.id, library.alpha, "the matching tab was not the one shown")
        XCTAssertEqual(node.container, .temporary(library.home))
        let tab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(server.requests.last { $0.path == "/page/search" }?.query, "q=alpha")
        XCTAssertNil(browser.liveTabs[library.alpha], "the matching tab stayed unloaded")

        try open()
        try type(addressFor("/page/raw"))
        try commandReturn()
        XCTAssertEqual(state.nodes[window.selectedNodeID!]?.url, server.url("/page/raw"))
    }

    func testClickingTheActionRowRunsIt() async throws {
        _ = try makeLibrary()
        try open()
        try type("alpha")
        XCTAssertEqual(bar.rows.map(\.kind.isAction), [false, true])
        bar.overlay.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(bar.overlay.table.action), to: bar.overlay.table.target, from: bar.overlay.table))
        XCTAssertFalse(bar.isOpen)
        try await waitForLoad(try XCTUnwrap(window.selectedTab), title: "Page search")
        XCTAssertEqual(server.requests.last { $0.path == "/page/search" }?.query, "q=alpha")
    }

    // MARK: Empty, invalid and blocked

    func testEmptyInputNeverNavigates() throws {
        _ = try makeLibrary()
        let nodes = state.nodes.count
        let requests = server.requests.count
        try open()
        try commandReturn()
        XCTAssertTrue(bar.isOpen, "⌘↩ with nothing typed does nothing")
        bar.setQuery("   \t ")
        try commandReturn()
        XCTAssertTrue(bar.isOpen)
        XCTAssertNil(bar.action)
        XCTAssertEqual(state.nodes.count, nodes)
        XCTAssertEqual(server.requests.count, requests)
        XCTAssertNil(bar.overlay.noticeText)
    }

    func testABlockedPortIsReportedInTheBarAndNothingOpens() async throws {
        _ = try makeLibrary()
        let nodes = state.nodes.count
        let selected = window.selectedNodeID
        try open()
        try type("localhost:22")
        XCTAssertEqual(selectedTitle(), "Open address")
        try returnKey()

        XCTAssertTrue(bar.isOpen, "an error keeps the bar")
        XCTAssertEqual(bar.overlay.noticeText, "Port 22 is blocked for web pages for security reasons.")
        XCTAssertEqual(bar.query, "localhost:22", "the input is kept")
        assertFocus(on: bar.overlay.field)
        XCTAssertEqual(state.nodes.count, nodes, "no tab was made")
        XCTAssertEqual(window.selectedNodeID, selected)
        try await saveScreenshot("77-command-bar-blocked-port")

        try commandReturn()
        XCTAssertTrue(bar.isOpen)
        XCTAssertEqual(state.nodes.count, nodes)

        try press("\u{7f}", keyCode: 51)
        XCTAssertNil(bar.overlay.noticeText, "editing clears the notice")
        XCTAssertEqual(bar.query, "localhost:2")
        try press("\u{7f}", keyCode: 51)
        try type("8080")
        try returnKey()
        XCTAssertFalse(bar.isOpen, "a corrected address opens")
        XCTAssertEqual(state.nodes[window.selectedNodeID!]?.url?.absoluteString, "http://localhost:8080")
    }

    func testOtherSchemesAreSearchedNeverOpened() async throws {
        _ = try makeLibrary()
        for text in ["javascript:alert(1)", "file:///etc/hosts", "data:text/html,hi"] {
            try open()
            bar.setQuery(text)
            XCTAssertEqual(bar.action?.kind, .searchWeb, text)
            try returnKey()
            XCTAssertFalse(bar.isOpen, text)
            let url = try XCTUnwrap(state.nodes[window.selectedNodeID!]?.url)
            XCTAssertEqual(url.host(), "127.0.0.1", "\(text) became a search at the provider, not a page of its own")
            XCTAssertEqual(url.path(), "/page/search")
        }
    }

    func testANonWebAddressIsRefusedWithANotice() throws {
        _ = try makeLibrary()
        let nodes = state.nodes.count
        try open()
        try type("about:blank")
        try returnKey()
        XCTAssertTrue(bar.isOpen)
        XCTAssertEqual(bar.overlay.noticeText, "Loon opens web addresses (http or https) and searches from here.")
        XCTAssertEqual(state.nodes.count, nodes)
    }

    // MARK: Current state at invocation

    func testTheTabOpensInTheProfileAndSpaceShownWhenItFires() async throws {
        let library = try makeLibrary()
        try open()
        try type("swift")
        window.show(space: library.otherSpace)
        XCTAssertTrue(bar.isOpen)
        XCTAssertEqual(window.profileID, library.other)
        let homeTabs = state.children(of: .temporary(library.home)).map(\.id)
        try returnKey()

        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(state.children(of: .temporary(library.home)).map(\.id), homeTabs, "the old space is untouched")
        let node = try XCTUnwrap(state.nodes[window.selectedNodeID!])
        XCTAssertEqual(node.container, .temporary(library.otherSpace))
        XCTAssertEqual(state.profileID(ofNode: node.id), library.other)
        try await waitForLoad(try XCTUnwrap(window.selectedTab), title: "Page search")
    }

    func testAStaleItemIsStillRefusedAndTheActionStaysAvailable() throws {
        let library = try makeLibrary()
        try open()
        try type("alpha")
        XCTAssertEqual(selectedTitle(), "Page alpha")
        try browser.tryPerform([.deleteNode(library.alpha, discardKeptItems: true)])
        XCTAssertEqual(selectedTitle(), "Search the web", "the selection moved to the action when its item went away")
        XCTAssertEqual(titles, [])
        try returnKey()
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(state.nodes[window.selectedNodeID!]?.container, .temporary(library.home))
    }

    // MARK: Durability

    func testAnOpenedAddressSurvivesARestartWithTheLibraryIntact() async throws {
        _ = try makeLibrary()
        try open()
        try type(addressFor("/page/restart"))
        try returnKey()
        let id = try XCTUnwrap(window.selectedNodeID)
        try await waitForLoad(try XCTUnwrap(window.selectedTab), title: "Page restart")
        let nodes = state.nodes.count

        try relaunch()
        XCTAssertEqual(state.nodes.count, nodes)
        XCTAssertEqual(state.nodes[id]?.url, server.url("/page/restart"))
        XCTAssertEqual(state.nodes[id]?.container, .temporary(window.spaceID))
        try open()
        try type("restart")
        XCTAssertEqual(titles.first, "Page restart", "the new tab is searchable like any other")
        XCTAssertEqual(bar.rows.last?.kind, .searchWeb)
    }
}
