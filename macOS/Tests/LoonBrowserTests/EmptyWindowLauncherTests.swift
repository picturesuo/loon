// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// A window with no tab to show opens the launcher for a new tab, as ⌘T would: a new window with none, and a
/// window whose last tab was closed or archived. Once: after Escape the empty page stays until the window has
/// shown a tab and is empty again. A session restored with tabs shows no launcher. All of it hidden: no
/// window comes on screen and the test process never becomes the active app (checked after every test).
@MainActor
final class EmptyWindowLauncherTests: ShellTestCase {
    var state: BrowserState { browser.state }

    func isOpen(_ target: BrowserWindowController? = nil) -> Bool { (target ?? window).commandBar?.isOpen == true }

    /// Lets the window's deferred look at its emptiness run, and anything it would open show up.
    func settle() async throws {
        try await Task.sleep(for: .milliseconds(150))
        window.window?.contentView?.layoutSubtreeIfNeeded()
    }

    func waitForLauncher(in target: BrowserWindowController? = nil, _ what: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("the launcher to open \(what)", timeout: 5, file: file, line: line) { self.isOpen(target) }
    }

    func escape(in target: BrowserWindowController? = nil) throws {
        let nsWindow = try XCTUnwrap((target ?? window).window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: nsWindow.windowNumber,
                                                   context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                   isARepeat: false, keyCode: 53))
        nsWindow.sendEvent(event)
    }

    func assertLauncherReady(in target: BrowserWindowController? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        let target = target ?? window!
        let bar = try XCTUnwrap(target.commandBar, file: file, line: line)
        XCTAssertTrue(bar.isOpen, file: file, line: line)
        XCTAssertEqual(bar.query, "", "nothing typed", file: file, line: line)
        XCTAssertNil(bar.selectedEntry, "nothing chosen, so Return gives a blank tab, as after ⌘T", file: file, line: line)
        XCTAssertTrue(target.window?.firstResponder === bar.overlay.field.currentEditor(), "the launcher's field has the keyboard", file: file, line: line)
        XCTAssertEqual(target.window?.isVisible, false, "the hidden window stays hidden", file: file, line: line)
        XCTAssertFalse(NSApp.isActive, "and takes no focus", file: file, line: line)
    }

    /// Closes every tab the window's space has, leaving the window with nothing to show.
    func closeEverything() {
        for node in temporaryNodes { window.closeNode(node.id) }
        XCTAssertNil(window.selectedTab)
    }

    func testClosingTheLastTabOpensTheLauncherOnceAndEscapeLeavesTheEmptyPage() async throws {
        let page = try await openTab("/page/one", title: "Page one")
        try await settle()
        XCTAssertFalse(isOpen(), "a window showing a tab has no launcher")

        // The last tab is closed (it goes to the archive): the launcher opens, as ⌘T would open it.
        window.close(page)
        XCTAssertNil(window.selectedTab)
        XCTAssertEqual(state.archiveEntries(in: window.profileID).count, 1)
        try await waitForLauncher("after the last tab closed")
        try assertLauncherReady()
        let nodes = state.nodes.count
        XCTAssertEqual(nodes, 0, "the launcher itself makes no tab")

        // Escape dismisses it and leaves the empty page.
        try escape()
        XCTAssertFalse(isOpen())
        XCTAssertEqual(state.nodes.count, nodes, "Escape opens nothing")
        XCTAssertNil(window.selectedTab)
        XCTAssertEqual(window.placeholder, .emptySpace(window.space.name))
        XCTAssertFalse(window.content.startView.isHidden, "the empty page shows")

        // It does not come back while the window stays empty, whatever redraws it.
        try await settle()
        XCTAssertFalse(isOpen(), "not on a later turn")
        let folder = NodeID()
        try browser.tryPerform([.createFolder(id: folder, title: "Later", at: Location(.kept(window.spaceID)))])
        window.window?.setContentSize(NSSize(width: 1000, height: 700))
        window.syncWithState()
        try await settle()
        XCTAssertFalse(isOpen(), "not after the library or the window changed")

        // Once the window has shown a tab and is empty again, it opens again.
        try performMenu("File", "New Tab")
        let bar = try XCTUnwrap(window.commandBar)
        bar.setQuery(server.url("/page/two").absoluteString)
        bar.activateSelection()
        let second = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(second, title: "Page two")
        try await settle()
        XCTAssertFalse(isOpen())
        try performMenu("File", "Close Tab")
        try await waitForLauncher("after the window became empty again")
        try assertLauncherReady()
    }

    func testTheOpenedLauncherActsAsCommandTDoes() async throws {
        closeEverything()
        try await waitForLauncher("in the emptied window")
        try assertLauncherReady()
        let bar = try XCTUnwrap(window.commandBar)

        // A typed address opens it in a new tab.
        bar.setQuery(server.url("/page/typed").absoluteString)
        bar.activateSelection()
        let typed = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(typed, title: "Page typed")
        XCTAssertFalse(isOpen())
        XCTAssertTrue(window.window?.firstResponder === typed.webView)

        // Return with nothing typed gives a blank tab with the address field ready.
        window.close(typed)
        try await waitForLauncher("after closing it")
        bar.activateSelection()
        XCTAssertFalse(isOpen())
        XCTAssertEqual(window.selectedTab?.isBlank, true)
        XCTAssertTrue(window.window?.firstResponder === window.sidebar.addressField.textField.currentEditor())
        try await settle()
        XCTAssertFalse(isOpen(), "a blank tab is a tab: no launcher over it")
    }

    /// A page that arrives from outside the launcher (a link another app opens) is not left under the launcher
    /// the empty window offered; a launcher with something typed in it stays.
    func testAPageOpenedFromElsewhereIsNotLeftUnderTheOfferedLauncher() async throws {
        closeEverything()
        try await waitForLauncher("in the emptied window")
        let arrived = try XCTUnwrap(window.newTab(url: server.url("/page/arrived")))
        XCTAssertFalse(isOpen(), "the untouched launcher gives way to the page")
        try await waitForLoad(arrived, title: "Page arrived")
        XCTAssertTrue(window.selectedTab === arrived)

        window.close(arrived)
        try await waitForLauncher("when the window is empty again")
        let bar = try XCTUnwrap(window.commandBar)
        bar.setQuery("half typed")
        let second = try XCTUnwrap(window.newTab(url: server.url("/page/second")))
        try await waitForLoad(second, title: "Page second")
        XCTAssertTrue(isOpen(), "a launcher being typed in is left alone")
        XCTAssertEqual(bar.query, "half typed")
        bar.close(restoringFocus: true)
    }

    func testANewWindowWithNoTabOpensTheLauncher() async throws {
        closeEverything()
        try await waitForLauncher("in the first window")
        try escape()

        // Another window on the same empty space. (Its controller is not kept past the relaunch below.)
        try await {
            let second = browser.openWindow(space: window.spaceID)
            XCTAssertFalse(isOpen(second), "not before the window has finished opening")
            try await waitForLauncher(in: second, "in a new window with no tab")
            try assertLauncherReady(in: second)
            XCTAssertFalse(isOpen(), "the first window, already dismissed, stays as it is")
            try escape(in: second)
            try await settle()
            XCTAssertFalse(isOpen(second))
        }()

        // A launch on a library with no tab: the restored window has nothing to show.
        try relaunch()
        XCTAssertNil(window.selectedTab)
        try await waitForLauncher("after a launch with no tab")
        try assertLauncherReady()
    }

    func testARestoredSessionWithTabsShowsNoLauncher() async throws {
        let page = try await openTab("/page/kept-open", title: "Page kept-open")
        let id = page.nodeID
        try relaunch()
        XCTAssertEqual(window.selectedNodeID, id, "the session came back with its tab")
        try await settle()
        try await settle()
        XCTAssertNil(window.commandBar, "no launcher was ever opened")
        let restored = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(restored, title: "Page kept-open")
        XCTAssertFalse(isOpen())

        // A staged launch, as the app does it, shows none either.
        browser.shutDown()
        try openBrowser()
        window = browser.openWindow(stagedRestore: true)
        try await settle()
        XCTAssertNil(window.commandBar)
        XCTAssertEqual(window.selectedNodeID, id)
    }

    func testArchivingOrMovingTheLastTabAwayOpensTheLauncher() async throws {
        let page = try await openTab("/page/idle", title: "Page idle")
        try await settle()
        XCTAssertFalse(isOpen())

        // Close All Tabs archives it.
        let closeAll = try XCTUnwrap(window.contextMenuItems(for: .temporary).first { $0.title == "Close All Tabs" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(closeAll.action), to: closeAll.target, from: closeAll))
        XCTAssertNil(state.nodes[page.nodeID])
        XCTAssertEqual(state.archiveEntries(in: window.profileID).count, 1)
        try await waitForLauncher("after the last tab was archived")
        try assertLauncherReady()
        try escape()

        // Reopened, then moved to another space: the window is empty again.
        try performMenu("File", "Reopen Closed Tab")
        let reopened = try XCTUnwrap(window.selectedTab)
        try await settle()
        XCTAssertFalse(isOpen())
        let other = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Elsewhere"))
        XCTAssertTrue(window.moveNodes([reopened.nodeID], to: Location(.temporary(other)), takeSelection: false))
        XCTAssertNil(window.selectedTab)
        try await waitForLauncher("after the last tab moved to another space")
        try assertLauncherReady()
    }

    func testClosingTheLastKeptTabOpensTheLauncherAndKeepsItsRow() async throws {
        let page = try await openTab("/page/kept", title: "Page kept")
        window.toggleKeep(page.nodeID)
        XCTAssertEqual(state.nodes[page.nodeID]?.isKept, true)
        try await settle()
        XCTAssertFalse(isOpen())
        window.closeNode(page.nodeID)
        XCTAssertNotNil(state.nodes[page.nodeID], "a kept tab keeps its row")
        XCTAssertNil(window.selectedTab, "but nothing is open")
        try await waitForLauncher("when nothing is open")
        try assertLauncherReady()
        try escape()
        // Open Again on its empty page shows the page, and no launcher.
        XCTAssertFalse(window.content.startView.actionButton.isHidden)
        window.content.startView.actionButton.performClick(nil)
        try await settle()
        XCTAssertNotNil(window.selectedTab)
        XCTAssertFalse(isOpen())
    }
}
