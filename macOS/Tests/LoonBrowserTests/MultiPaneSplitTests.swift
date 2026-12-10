// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Split view with three and four live pages, as a person uses it, hidden: three side by side, four in two
/// rows of two, every page the same live page as its tab (typed text and scripts intact, never reloaded)
/// through adding, focusing, reordering, resizing, removing and closing pages, a narrow window, popups and
/// a relaunch.
@MainActor
final class MultiPaneSplitTests: ShellTestCase {
    /// What XCTest records for this test at warning severity, such as AppKit reporting constraints it had to
    /// break. XCTest records issues on the test's own thread, the main thread here.
    nonisolated(unsafe) private var warnings: [String] = []

    override func record(_ issue: XCTIssue) {
        if issue.severity == .warning { warnings.append(issue.compactDescription) }
        super.record(issue)
    }

    override func tearDown() async throws {
        XCTAssertEqual(warnings.filter { $0.contains("Conflicting constraints") }, [], "AppKit broke no constraint")
        try await super.tearDown()
    }

    var state: BrowserState { browser.state }
    var space: SpaceID { window.spaceID }
    var root: NSView { window.window!.contentView! }

    /// A page with a text field holding `typed`, and a script token that a reload would replace.
    func livePage(_ name: String, typed: String) async throws -> (tab: BrowserTab, token: String) {
        let tab = try await openTab("/form?\(name)", title: "Form")
        try await js("document.getElementById('field').value = \(String(reflecting: typed))", in: tab)
        let raw = try await js("return window.__token", in: tab)
        let token = try XCTUnwrap(raw as? String)
        return (tab, token)
    }

    /// Every page still holds what was typed into it and the same script, with one request each.
    func assertUnreloaded(_ pages: [(tab: BrowserTab, token: String)], _ typed: [String],
                          file: StaticString = #filePath, line: UInt = #line) async throws {
        for (page, text) in zip(pages, typed) {
            let value = try await js("return document.getElementById('field').value", in: page.tab) as? String
            XCTAssertEqual(value, text, "typed text survived", file: file, line: line)
            let token = try await js("return window.__token", in: page.tab) as? String
            XCTAssertEqual(token, page.token, "same page, no reload", file: file, line: line)
            XCTAssertEqual(page.tab.committedNavigationCount, 1, file: file, line: line)
        }
    }

    func assertPanes(_ tabs: [BrowserTab], focused: BrowserTab, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(state.splitViews[space]?.members, tabs.map(\.nodeID), "the split's pages in order", file: file, line: line)
        let panes = window.pageArea.panes
        XCTAssertEqual(panes.count, tabs.count, file: file, line: line)
        for (pane, tab) in zip(panes, tabs) {
            XCTAssertTrue(pane.shownTab === tab, "pane shows \(tab.displayTitle)", file: file, line: line)
            XCTAssertTrue(tab.webView?.window === window.window && tab.webView.map { $0.isDescendant(of: pane.view) } == true,
                          "\(tab.displayTitle) is live in its pane", file: file, line: line)
            XCTAssertEqual(pane.isFocusedPane, tab === focused, file: file, line: line)
        }
        XCTAssertTrue(window.selectedTab === focused, "the focused pane is the selected page", file: file, line: line)
    }

    func frames() -> [NSRect] { window.pageArea.panes.map { $0.view.frame } }

    /// Three pages side by side, then four in two rows, built from the menu, a row's menu and the keyboard,
    /// with focus moving in every direction and nothing reloaded.
    func testThreeAndFourLivePagesShareTheWindowWithoutReloading() async throws {
        let typed = ["first draft", "second draft", "third draft", "fourth draft"]
        var pages: [(tab: BrowserTab, token: String)] = []
        for (index, text) in typed.enumerated() { pages.append(try await livePage("p\(index)", typed: text)) }
        let tabs = pages.map(\.tab)
        window.select(tabs[0])
        try performContextMenu("Open in Split View", for: tabs[1].nodeID)
        try performContextMenu("Add to Split View", for: tabs[2].nodeID)
        assertPanes(Array(tabs.prefix(3)), focused: tabs[2])
        root.layoutSubtreeIfNeeded()
        var shown = frames()
        XCTAssertEqual(Set(shown.map(\.minY)).count, 1, "three side by side")
        XCTAssertTrue(shown[0].maxX < shown[1].minX && shown[1].maxX < shown[2].minX, "left to right, divided")
        XCTAssertEqual(shown[0].width, shown[2].width, accuracy: 2, "equal shares to start")
        XCTAssertGreaterThanOrEqual(shown.map(\.width).min() ?? 0, PageAreaController.minimumThirdWidth)
        XCTAssertEqual(window.pageArea.grid.dividers.count, 2)
        try await saveScreenshot("split-3-light", appearance: .aqua)
        try await saveScreenshot("split-3-dark", appearance: .darkAqua)

        // The keyboard moves left and right; a click into a pane focuses it.
        try performMenu("Tabs", "Focus Left Side")
        XCTAssertTrue(window.selectedTab === tabs[1])
        window.focus(window.pageArea.panes[0])
        XCTAssertTrue(window.selectedTab === tabs[0])
        XCTAssertFalse(window.validateMenuItem(try XCTUnwrap(MainMenu.make().item(withTitle: "Tabs")?.submenu?.item(withTitle: "Focus Left Side"))))

        // A fourth page makes two rows of two.
        try performContextMenu("Add to Split View", for: tabs[3].nodeID)
        assertPanes(tabs, focused: tabs[3])
        root.layoutSubtreeIfNeeded()
        shown = frames()
        XCTAssertEqual(shown[0].minY, shown[1].minY, accuracy: 0.5)
        XCTAssertEqual(shown[2].minY, shown[3].minY, accuracy: 0.5)
        XCTAssertGreaterThan(shown[2].minY, shown[0].maxY, "the second row is below the first")
        XCTAssertEqual(shown[0].minX, shown[2].minX, accuracy: 0.5)
        XCTAssertEqual(window.pageArea.grid.dividers.count, 3, "one in each row and one between the rows")
        XCTAssertFalse(try isEnabled("Open in Split View"), "four pages at most")
        XCTAssertEqual(window.sidebarSplitMenu().items.first { $0.identifier?.rawValue == "split.chooseTab" }?.isEnabled,
                       false, "the sidebar cannot insert a fifth pane")
        XCTAssertFalse(window.contextMenuItems(for: tabs[0].nodeID).contains { $0.title.hasSuffix("Split View") && $0.action == #selector(BrowserWindowController.openInSplitView(_:)) },
                       "a page shows once: its menu offers no way to add it again")
        try performMenu("Tabs", "Focus Pane Above")
        XCTAssertTrue(window.selectedTab === tabs[1], "above the bottom right is the top right")
        try performMenu("Tabs", "Focus Left Side")
        XCTAssertTrue(window.selectedTab === tabs[0])
        try performMenu("Tabs", "Focus Pane Below")
        XCTAssertTrue(window.selectedTab === tabs[2])
        try await saveScreenshot("split-4-light", appearance: .aqua)
        try await saveScreenshot("split-4-dark", appearance: .darkAqua)
        window.window?.appearance = nil

        // VoiceOver names each pane by where it is, its row and the dividers.
        XCTAssertEqual(window.pageArea.panes.map { $0.view.accessibilityLabel() },
                       ["Top left page", "Top right page", "Bottom left page, focused", "Bottom right page"])
        XCTAssertEqual(window.pageArea.grid.dividers.map { $0.accessibilityLabel() },
                       ["Divider between the top left and top right pages", "Divider between the bottom left and bottom right pages",
                        "Divider between the top and bottom pages"])
        XCTAssertTrue(cell(of: tabs[1])?.accessibilityLabel()?.contains("in split view at the top right") ?? false)

        // Reordering trades places without a reload.
        try performMenu("Tabs", "Move Right in Split View")
        assertPanes([tabs[0], tabs[1], tabs[3], tabs[2]], focused: tabs[2])
        try performMenu("Tabs", "Move Left in Split View")
        assertPanes(tabs, focused: tabs[2])
        try await assertUnreloaded(pages, typed)
    }

    func isEnabled(_ title: String) throws -> Bool {
        window.validateMenuItem(try XCTUnwrap(MainMenu.make().item(withTitle: "Tabs")?.submenu?.item(withTitle: title)))
    }

    /// Dragged shares are saved, row by row and between rows, and come back with the order and focus after a
    /// relaunch, with every page loaded.
    func testSharesOrderAndFocusComeBackAfterARelaunch() async throws {
        var tabs: [BrowserTab] = []
        for index in 0..<4 { tabs.append(try await openTab("/page/r\(index)", title: "Page r\(index)")) }
        window.select(tabs[0])
        try performContextMenu("Open in Split View", for: tabs[1].nodeID)
        try performContextMenu("Add to Split View", for: tabs[2].nodeID)
        try performContextMenu("Add to Split View", for: tabs[3].nodeID)
        window.focus(window.pageArea.panes[1])
        root.layoutSubtreeIfNeeded()
        let grid = window.pageArea.grid
        let top = grid.dividers[0], between = grid.dividers[2]
        drag(top, toX: (grid.bounds.width * 0.65).rounded())
        drag(between, toY: (grid.bounds.height * 0.4).rounded())
        try await wait("shares saved") {
            let split = self.state.splitViews[self.space]
            return abs((split?.widths[0] ?? 0) - 0.65) < 0.01 && abs((split?.topShare ?? 0) - 0.4) < 0.01
        }
        let saved = try XCTUnwrap(state.splitViews[space])
        XCTAssertEqual(saved.widths[2], 0.5, accuracy: 0.0001, "the bottom row kept its own shares")
        XCTAssertTrue(saved.sharesAreValid)
        root.layoutSubtreeIfNeeded()
        let before = frames()

        try relaunch()
        let restored = try tabs.map { try XCTUnwrap(browser.liveTabs[$0.nodeID], "every page of the split loads") }
        for tab in restored { try await waitForLoad(tab) }
        XCTAssertEqual(state.splitViews[window.spaceID], saved, "pages, order and shares come back bit for bit")
        XCTAssertTrue(window.selectedTab === restored[1], "with the focused page")
        root.layoutSubtreeIfNeeded()
        for (frame, old) in zip(frames(), before) {
            XCTAssertEqual(frame.width, old.width, accuracy: 1)
            XCTAssertEqual(frame.height, old.height, accuracy: 1)
        }
        try await saveScreenshot("split-4-after-relaunch")
    }

    /// Closing or removing a page of a larger split keeps the others together; the keyboard goes to the page
    /// that takes its place only when the closed one had it. A background link keeps the split, and a window too
    /// narrow for three columns shows the focused page alone and says so.
    func testClosingRemovingPopupsAndANarrowWindow() async throws {
        let typed = ["a", "b", "c", "d"]
        var pages: [(tab: BrowserTab, token: String)] = []
        for (index, text) in typed.enumerated() { pages.append(try await livePage("c\(index)", typed: text)) }
        let tabs = pages.map(\.tab)
        window.select(tabs[0])
        for (index, tab) in tabs.dropFirst().enumerated() {
            try performContextMenu(index == 0 ? "Open in Split View" : "Add to Split View", for: tab.nodeID)
        }
        window.focus(window.pageArea.panes[1])

        // Removing an inactive page leaves three side by side, the focus where it was, the page open as a tab.
        try performContextMenu("Remove from Split View", for: tabs[3].nodeID)
        assertPanes(Array(tabs.prefix(3)), focused: tabs[1])
        XCTAssertNotNil(state.nodes[tabs[3].nodeID], "the page stays open")
        XCTAssertNil(tabs[3].webView?.window, "and leaves the window until it is selected")

        // Closing the focused page hands the keyboard to the page taking its place.
        try performMenu("File", "Close Tab")
        XCTAssertTrue(tabs[1].isClosed)
        assertPanes([tabs[0], tabs[2]], focused: tabs[2])

        // Back to three: a background link opens a tab and keeps the split.
        try performContextMenu("Add to Split View", for: tabs[3].nodeID)
        assertPanes([tabs[0], tabs[2], tabs[3]], focused: tabs[3])
        window.select(tabs[0])
        let opened = temporaryNodes.count
        try await js("""
            const a = document.createElement('a'); a.id = 'bg'; a.href = '/page/background'; a.textContent = 'bg';
            document.body.appendChild(a);
            """, in: tabs[0])
        try await click(elementID: "bg", in: tabs[0], modifiers: [.command])
        try await wait("background tab") { self.temporaryNodes.count == opened + 1 }
        assertPanes([tabs[0], tabs[2], tabs[3]], focused: tabs[0])

        // Too narrow for three columns and not allowed to grow: the focused page alone, with a notice.
        let nsWindow = try XCTUnwrap(window.window)
        nsWindow.maxSize = NSSize(width: 900, height: 2000)
        nsWindow.setFrame(NSRect(x: 0, y: 0, width: 880, height: 700), display: false)
        window.select(tabs[2])
        XCTAssertFalse(window.pageArea.isSplit)
        XCTAssertTrue(window.content.shownTab === tabs[2])
        XCTAssertEqual(window.sidebar.noticeView.text?.hasPrefix(BrowserWindowController.tooNarrowNotice("Form", pages: 3).prefix(40).description), true)
        XCTAssertTrue(window.sidebar.noticeView.text?.contains("all 3 pages") ?? false)
        nsWindow.maxSize = NSSize(width: 10_000, height: 10_000)
        nsWindow.setFrame(NSRect(x: 0, y: 0, width: 1500, height: 820), display: false)
        XCTAssertTrue(window.pageArea.isSplit, "wide enough again, all three show")
        XCTAssertGreaterThanOrEqual(nsWindow.contentMinSize.width, window.sidebarWidth + PageAreaController.minimumWidth(for: 3))
        try await assertUnreloaded([pages[0], pages[2], pages[3]], [typed[0], typed[2], typed[3]])
    }
}
