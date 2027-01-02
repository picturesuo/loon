// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

@MainActor
final class PaneControlsTests: ShellTestCase {
    /// Exercise both the window's pre-click focus monitor and the actual button target at that point.
    private func press(_ button: NSButton, file: StaticString = #filePath, line: UInt = #line) throws {
        let nsWindow = try XCTUnwrap(window.window)
        let root = try XCTUnwrap(nsWindow.contentView)
        root.layoutSubtreeIfNeeded()
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let hit = root.hitTest(try XCTUnwrap(root.superview).convert(center, from: nil))
        XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true, "button owns its hit area", file: file, line: line)
        XCTAssertTrue(button.isEnabled, file: file, line: line)
        window.noteMouseDown(try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: [],
            timestamp: 0, windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        button.performClick(nil)
    }

    func testTuckedSplitChromeKeepsWindowButtonsAndPaneTargetsSeparate() async throws {
        let notes = try await openTab("/split-docs", title: "Project Notes")
        let chat = try await openTab("/split-chat", title: "Team Chat")
        window.select(notes)
        window.openSplitView(with: chat.nodeID)
        let nsWindow = try XCTUnwrap(window.window), area = try XCTUnwrap(window.pageArea)
        let root = try XCTUnwrap(nsWindow.contentView?.superview)
        window.sidebarItem.isCollapsed = true
        func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: root) }
        try await wait("cards take the sidebar's room") {
            root.layoutSubtreeIfNeeded()
            return abs(frame(area.grid).minX - 10) < 1
        }
        XCTAssertEqual(nsWindow.titleVisibility, .hidden)
        let first = try XCTUnwrap(window.content.paneHeader)
        _ = try XCTUnwrap(area.trailing?.paneHeader)
        // Nothing stays above the cards: they reach the island's top, each with its own bar.
        XCTAssertEqual(frame(area.grid).maxY, root.bounds.maxY - 10, accuracy: 1, "Arc's 10 pt split margin")
        XCTAssertEqual(frame(first).maxY, frame(area.grid).maxY, accuracy: 1)
        XCTAssertEqual(frame(window.content.webContainer).maxY, frame(first).minY, accuracy: 1)
        // The window buttons wait on the peek, so none covers a card's button.
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            XCTAssertTrue(try XCTUnwrap(nsWindow.standardWindowButton(kind)).isHidden)
        }
        try press(first.reload)
        XCTAssertTrue(window.selectedTab === notes)

        // A third column cannot fit. Explain it on screen without reopening the tucked sidebar.
        nsWindow.setContentSize(NSSize(width: 760, height: 700))
        nsWindow.maxSize = nsWindow.frame.size
        let original = window.shownSplit, size = nsWindow.frame, count = browser.state.nodes.count
        window.openSplitView()
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.sizeNotice.text, BrowserWindowController.addPaneSizeNotice)
        XCTAssertFalse(area.sizeNotice.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(frame(area.grid).contains(frame(area.sizeNotice)))
        XCTAssertTrue(window.sidebarItem.isCollapsed)
        XCTAssertNotEqual(window.commandBar?.isOpen, true)
        XCTAssertEqual(nsWindow.frame, size)
        XCTAssertEqual(window.shownSplit, original)
        XCTAssertEqual(browser.state.nodes.count, count)

        // Docking from the peek with the other card selected leaves that card selected and remembered.
        window.select(chat)
        XCTAssertEqual(window.space.selectedNodeID, chat.nodeID)
        window.peek.show()
        finishRunLoopTurn()
        window.splitController.toggleSidebar(nil)
        try await wait("sidebar shown") { !self.window.sidebarItem.isCollapsed }
        XCTAssertTrue(window.selectedTab === chat, "the selected card stays selected")
        XCTAssertEqual(window.space.selectedNodeID, chat.nodeID, "the remembered card stays the selected one")
    }

    func testNavigationButtonsUseTheClickedPanesHistoryAndKeyboard() async throws {
        let left = try await openTab("/split-docs", title: "Project Notes")
        let right = try await openTab("/split-chat", title: "Team Chat")
        window.select(left)
        window.openSplitView(with: right.nodeID)
        let header = try XCTUnwrap(window.content.paneHeader)
        let sibling = try XCTUnwrap(window.pageArea.trailing?.paneHeader)
        XCTAssertFalse(header.back.isEnabled)
        XCTAssertFalse(header.forward.isEnabled)
        XCTAssertEqual(header.site.stringValue, "127.0.0.1:\(server.port)")
        XCTAssertEqual(SplitPaneHeader.siteName(URL(string: "https://someone:password@site.invalid:8443/p?q=secret#f")), "site.invalid:8443")
        XCTAssertNil(SplitPaneHeader.siteName(URL(fileURLWithPath: "/private/example")))
        let originalView = left.webView
        let otherToken = try await js("return window.__token", in: right) as? String
        left.load(server.url("/page/story"))
        try await waitForLoad(left, title: "Page story")
        try await wait("left back enabled") { header.back.isEnabled }
        try press(header.back)
        try await waitForLoad(left, title: "Project Notes")
        XCTAssertTrue(window.selectedTab === left && window.window?.firstResponder === left.webView)
        try await wait("left forward enabled") { header.forward.isEnabled }
        window.focusSplitPane(.right)
        try press(header.forward)
        try await waitForLoad(left, title: "Page story")
        XCTAssertTrue(window.selectedTab === left && window.window?.firstResponder === left.webView)
        window.focusSplitPane(.right)
        let commits = left.committedNavigationCount
        try press(header.reload)
        try await wait("reload of left only") { left.committedNavigationCount == commits + 1 && !left.isLoading }
        XCTAssertTrue(window.selectedTab === left && window.window?.firstResponder === left.webView)
        XCTAssertTrue(left.webView === originalView)
        XCTAssertFalse(sibling.back.isEnabled || sibling.forward.isEnabled)
        XCTAssertEqual(right.committedNavigationCount, 1)
        let after = try await js("return window.__token", in: right) as? String
        XCTAssertEqual(after, otherToken)
    }

    func testFourCardsReflowThroughRemoveWithoutDestroyingTheirPages() async throws {
        var pages: [BrowserTab] = []
        for i in 0..<4 {
            let tab = try await openTab("/form?\(i)", title: "Form")
            try await js("document.getElementById('field').value = 'draft \(i)'", in: tab)
            pages.append(tab)
        }
        window.select(pages[0])
        for page in pages.dropFirst() { window.openSplitView(with: page.nodeID) }
        window.focusSplitPane(.up) // top right, not the successor of top left after every removal
        let nsWindow = try XCTUnwrap(window.window)
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        for pane in window.pageArea.panes {
            let header = try XCTUnwrap(pane.paneHeader)
            XCTAssertFalse(header.isHidden)
            XCTAssertEqual(pane.view.layer?.masksToBounds, true)
            XCTAssertEqual(pane.view.layer?.cornerRadius, PageAreaController.islandRadius)
            XCTAssertEqual(pane.view.bounds.height - pane.webContainer.bounds.height, SplitPaneHeader.height, accuracy: 0.5)
            let tab = try XCTUnwrap(pane.shownTab)
            let webView = try XCTUnwrap(tab.webView)
            XCTAssertEqual(webView.frame, pane.webContainer.bounds)
            // AppKit has laid out the card. The page's resize is delivered across a process boundary.
            try await waitAsync("the document viewport matches its pane body") {
                let height = try? await self.js("return window.innerHeight", in: tab) as? NSNumber
                return height.map { abs($0.doubleValue - pane.webContainer.bounds.height) <= 1 } == true
            }
            for (button, label) in [(header.back, "Back"), (header.forward, "Forward"), (header.reload, "Reload Page"),
                                    (header.remove, "Remove Pane from Split")] {
                XCTAssertEqual(button.toolTip, label)
                XCTAssertEqual(button.accessibilityLabel(), label)
                XCTAssertGreaterThanOrEqual(button.bounds.height, 24)
            }
        }
        // Background bottom left's successor is bottom right, but the top right must keep focus.
        try press(try XCTUnwrap(window.pageArea.panes[2].paneHeader).remove)
        XCTAssertEqual(window.shownSplit?.members, [pages[0], pages[1], pages[3]].map(\.nodeID))
        XCTAssertTrue(window.selectedTab === pages[1] && nsWindow.firstResponder === pages[1].webView)
        try press(try XCTUnwrap(window.pageArea.panes[1].paneHeader).remove)
        XCTAssertTrue(window.selectedTab === pages[3] && nsWindow.firstResponder === pages[3].webView)
        try press(try XCTUnwrap(window.pageArea.panes[0].paneHeader).remove)
        XCTAssertNil(window.shownSplit)
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.content.paneHeader?.isHidden == true)
        XCTAssertEqual(window.content.webContainer.bounds.size, window.content.view.bounds.size)
        for (i, tab) in pages.enumerated() {
            XCTAssertFalse(tab.isClosed)
            XCTAssertEqual(tab.committedNavigationCount, 1)
            let draft = try await js("return document.getElementById('field').value", in: tab) as? String
            XCTAssertEqual(draft, "draft \(i)")
        }
        let blank = try XCTUnwrap(window.newTab(activate: false))
        window.openSplitView(with: blank.nodeID)
        window.focusSplitPane(.left)
        try press(try XCTUnwrap(window.pageArea.trailing?.paneHeader).remove)
        XCTAssertNil(browser.state.nodes[blank.nodeID], "an untouched removed blank doesn't linger")
        XCTAssertTrue(window.selectedTab === pages[3])
    }

    func testAddPaneChooserIsScopedFromTwoThroughFourAndCancelsWithoutSideEffects() async throws {
        let home = window.spaceID, away = SpaceID()
        try browser.tryPerform([.createSpace(id: away, profileID: window.profileID, name: "Away")])
        window.show(space: away)
        let awayTab = try await openTab("/page/private", title: "Page private")
        window.show(space: home)
        let source = try await openTab("/split-docs", title: "Project Notes")
        let candidate = try await openTab("/split-chat?secret#one", title: "Team Chat")
        window.select(source)
        window.focusShownPage()
        let nsWindow = try XCTUnwrap(window.window)
        let count = browser.state.nodes.count, frame = nsWindow.frame
        // Ordinary launcher command adds the empty pane and opens Add Pane in it; Escape removes the pane and
        // returns to the page, not a detached field editor.
        try performMenu("File", "New Tab")
        let bar = try XCTUnwrap(window.commandBar)
        bar.setQuery("open in split view")
        XCTAssertEqual(bar.selectedTarget, .command(.openSplitView))
        bar.activateSelection()
        XCTAssertTrue(bar.overlay.field.accessibilityLabel()?.contains("Add a pane") == true)
        XCTAssertEqual(bar.placement?.targetPane, 1)
        XCTAssertEqual(bar.results.map(\.target), [.node(candidate.nodeID)])
        XCTAssertFalse(bar.results.contains { $0.address?.contains("secret") == true || $0.target == .node(awayTab.nodeID) })
        XCTAssertEqual(bar.selectedTarget, .node(candidate.nodeID), "the tab shown before this one is chosen")
        bar.setQuery("split")
        XCTAssertFalse(bar.rows.contains { $0.kind == .command })
        bar.overlay.cancelOperation(nil)
        XCTAssertTrue(nsWindow.firstResponder === source.webView)
        XCTAssertNil(window.shownSplit)
        XCTAssertEqual(browser.state.nodes.count, count)
        XCTAssertEqual(nsWindow.frame, frame)

        // Return with nothing typed puts the tab shown before this one in the split.
        window.openSplitView()
        bar.activateSelection()
        XCTAssertEqual(window.shownSplit?.members, [source, candidate].map(\.nodeID))
        XCTAssertEqual(browser.state.nodes.count, count)
        XCTAssertTrue(window.selectedTab === candidate && candidate.committedNavigationCount == 1)
        let divider = try XCTUnwrap(window.pageArea.grid.dividers.first)
        _ = divider.accessibilityPerformIncrement()
        window.saveSplitResize()
        let saved = browser.state.splitViews[window.spaceID]
        for dismiss in 0..<3 {
            window.openSplitView()
            XCTAssertEqual(bar.placement?.targetPane, 2)
            XCTAssertNil(bar.targetMember)
            bar.setQuery("some words")
            switch dismiss {
            case 0: try performMenu("File", "New Tab")
            case 1: bar.overlay.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
                location: .zero, modifierFlags: [], timestamp: 0, windowNumber: nsWindow.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)))
            default: window.showDownloads(nil); window.shelf?.close(restoringFocus: true)
            }
            XCTAssertFalse(bar.isOpen)
            XCTAssertEqual(browser.state.nodes.count, count)
            XCTAssertEqual(window.shownSplit, saved)
            XCTAssertNotNil(window.waitingPane, "closing the launcher leaves the empty pane waiting")
        }
        window.openSplitView()
        bar.setQuery("local search words")
        bar.activateSelection()
        let third = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(third, title: "Page search")
        XCTAssertEqual(window.shownSplit?.members, [source, candidate, third].map(\.nodeID))
        window.openSplitView()
        XCTAssertEqual(bar.placement?.targetPane, 3)
        XCTAssertEqual(bar.placement?.isOverPane, true)
        bar.setQuery(server.url("/page/fourth").absoluteString)
        bar.performRawInput()
        let fourth = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(fourth, title: "Page fourth")
        XCTAssertEqual(window.shownSplit?.members, [source, candidate, third, fourth].map(\.nodeID))
        XCTAssertEqual(browser.state.nodes.count, count + 2, "exactly one tab for each new address/search")
        window.openSplitView()
        XCTAssertFalse(bar.isOpen, "no fifth pane")
    }

    /// Asked for: in a split, the site named in a pane's header (such as robinhood.com) could not be pressed "to search
    /// something different". A click there opens the launcher for that pane with the page's address selected; what is
    /// entered loads in that pane, the other stays as it is, and Escape or a click away changes nothing.
    func testClickingAPanesSiteSearchesSomethingElseInThatPaneOnly() async throws {
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        let left = try await openTab("/split-docs", title: "Project Notes")
        let right = try await openTab("/split-chat", title: "Team Chat")
        window.select(left)
        window.openSplitView(with: right.nodeID)
        window.focusSplitPane(.left)
        let header = try XCTUnwrap(window.pageArea.trailing?.paneHeader)
        let leftToken = try await js("return window.__token", in: left) as? String
        let nsWindow = try XCTUnwrap(window.window)

        func clickSite() throws {
            let root = try XCTUnwrap(nsWindow.contentView)
            root.layoutSubtreeIfNeeded()
            let center = header.site.convert(NSPoint(x: header.site.bounds.midX, y: header.site.bounds.midY), to: nil)
            let hit = try XCTUnwrap(root.hitTest(try XCTUnwrap(root.superview).convert(center, from: nil)))
            let control = try XCTUnwrap(sequence(first: hit, next: \.superview).first { ($0 as? NSControl)?.action != nil } as? NSControl,
                                        "the site name is pressable")
            window.noteMouseDown(try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: [],
                timestamp: 0, windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            control.performClick(nil)
        }

        try clickSite()
        let bar = try XCTUnwrap(window.commandBar)
        XCTAssertTrue(bar.isOpen, "the click opens the launcher")
        XCTAssertTrue(window.selectedTab === right && window.pageArea.panes[1].isFocusedPane, "the clicked pane has the keyboard")
        XCTAssertEqual(bar.targetMember, right.nodeID, "what opens goes in the clicked pane")
        let address = server.url("/split-chat").absoluteString
        XCTAssertEqual(bar.overlay.field.stringValue, address)
        let editor = try XCTUnwrap(bar.overlay.field.currentEditor(), "the field has the keyboard")
        XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: (address as NSString).length), "typing replaces the address")

        let before = browser.state
        bar.overlay.cancelOperation(nil)
        XCTAssertFalse(bar.isOpen)
        try clickSite()
        bar.overlay.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(browser.state, before, "Escape and a click away change nothing")
        XCTAssertEqual(right.committedNavigationCount, 1)

        try clickSite()
        bar.setQuery(server.url("/page/robin").absoluteString)
        bar.activateSelection()
        let opened = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(opened, title: "Page robin")
        XCTAssertEqual(window.shownSplit?.members, [left.nodeID, opened.nodeID], "the new page took the clicked pane's place")
        XCTAssertTrue(window.pageArea.panes[0].shownTab === left)
        XCTAssertTrue(window.pageArea.panes[1].shownTab === opened)
        XCTAssertEqual(left.committedNavigationCount, 1, "the other pane did not reload")
        let leftAfter = try await js("return window.__token", in: left) as? String
        XCTAssertEqual(leftAfter, leftToken)
    }

    /// Asked for: when splitting, suggest the previously opened tab so Return alone adds it to the split.
    func testAddPaneSuggestsTheTabShownLastSoReturnJoinsIt() async throws {
        let older = try await openTab("/page/mike", title: "Page mike")
        let previous = try await openTab("/page/zulu", title: "Page zulu")
        let shown = try await openTab("/page/alpha", title: "Page alpha")
        window.focusShownPage()
        window.openSplitView()
        let bar = try XCTUnwrap(window.commandBar)
        XCTAssertTrue(bar.isOpen)
        // Most recently shown first, not A to Z, with the tab left last chosen.
        XCTAssertEqual(bar.results.map(\.target), [previous, older].map { .node($0.nodeID) })
        XCTAssertEqual(bar.selectedTarget, .node(previous.nodeID))
        bar.setQuery("mike")
        XCTAssertEqual(bar.selectedTarget, .node(older.nodeID), "typing chooses the top match")
        bar.setQuery("")
        XCTAssertEqual(bar.selectedTarget, .node(previous.nodeID), "clearing the field chooses the last tab again")
        bar.activateSelection()
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(window.shownSplit?.members, [shown, previous].map(\.nodeID))
    }

    func testImpossibleFitIsRefusedAndCancellationRestoresTheWindow() async throws {
        let tab = try await openTab("/form", title: "Form")
        let count = browser.state.nodes.count
        let w = try XCTUnwrap(window.window)
        w.setContentSize(NSSize(width: 760, height: 700))
        let narrow = w.frame
        w.maxSize = narrow.size
        window.openSplitView()
        XCTAssertNotEqual(window.commandBar?.isOpen, true)
        XCTAssertEqual(window.sidebar.noticeView.text, BrowserWindowController.addPaneSizeNotice)
        XCTAssertNil(window.waitingPane)
        w.maxSize = NSSize(width: 10000, height: 10000)
        window.openSplitView()
        let bar = try XCTUnwrap(window.commandBar)
        XCTAssertTrue(bar.isOpen)
        XCTAssertNotNil(window.waitingPane)
        XCTAssertGreaterThan(w.frame.width, narrow.width, "the empty pane grows the window it needs")
        bar.setQuery(server.url("/page/chosen").absoluteString)
        bar.overlay.cancelOperation(nil)
        XCTAssertTrue(window.selectedTab === tab)
        XCTAssertNil(window.shownSplit)
        XCTAssertNil(window.waitingPane)
        XCTAssertEqual(browser.state.nodes.count, count)
        XCTAssertEqual(tab.committedNavigationCount, 1)
        XCTAssertEqual(w.frame, narrow, "cancelling gives the growth back")
        // Room lost after opening: the empty pane goes with the room notice, and nothing is added or saved.
        window.openSplitView()
        XCTAssertNotNil(window.waitingPane)
        bar.setQuery(server.url("/page/chosen").absoluteString)
        w.maxSize = narrow.size
        XCTAssertTrue((w.firstResponder as? NSTextView)?.delegate === bar.overlay.field, "the launcher has the keyboard")
        w.setFrame(narrow, display: false)
        XCTAssertNil(window.waitingPane)
        XCTAssertFalse(bar.isOpen)
        XCTAssertTrue(w.firstResponder === tab.webView, "the page takes back the keyboard the launcher had")
        XCTAssertEqual(window.sidebar.noticeView.text, BrowserWindowController.addPaneSizeNotice)
        XCTAssertNil(window.shownSplit)
        XCTAssertEqual(browser.state.nodes.count, count)
        XCTAssertEqual(tab.committedNavigationCount, 1)
        w.maxSize = NSSize(width: 10000, height: 10000)
        window.openSplitView()
        bar.setQuery(server.url("/page/chosen").absoluteString)
        bar.activateSelection()
        XCTAssertEqual(window.shownSplit?.members.count, 2)
        XCTAssertGreaterThan(w.frame.width, narrow.width)
        window.openSplitView()
        XCTAssertEqual(bar.placement?.targetPane, 2)
        XCTAssertEqual(bar.placement?.isOverPane, true, "the narrow third pane keeps its card inside")
        XCTAssertNil(bar.targetMember, "the card adds a pane; it cannot replace a page")
        bar.setQuery(server.url("/page/third").absoluteString)
        bar.activateSelection()
        XCTAssertEqual(window.shownSplit?.members.count, 3)
    }
}
