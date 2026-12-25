// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime
import XCTest
@testable import LoonBrowser

/// Sidebar editing (machine 5 of docs/state-machines.md) in a hidden window: an inline rename ends only on
/// Return, a click elsewhere, Escape or the node's removal; a reload asked for meanwhile waits for it; a width
/// drag is saved to the space it was made in; and no window keeps a drop hint once the drag is over.
@MainActor
final class SidebarEditingTests: ShellTestCase {
    var sidebar: SidebarViewController { window.sidebar }
    var state: BrowserState { browser.state }

    private func layout() { window.window?.contentView?.layoutSubtreeIfNeeded() }

    private func makeFolder(_ title: String = "Research") throws -> NodeID {
        let folder = NodeID()
        try browser.tryPerform([.createFolder(id: folder, title: title, at: Location(.kept(window.spaceID)))])
        layout()
        return folder
    }

    /// Starts a rename and types `text` into the field, as a person would.
    @discardableResult
    private func type(_ text: String, renaming id: NodeID) throws -> NSTextView {
        sidebar.beginRename(id)
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView, "the rename field is editing")
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        return editor
    }

    private func dragDivider(to width: CGFloat) {
        window.splitController.splitView.setPosition(width, ofDividerAt: 0)
        NotificationCenter.default.post(name: NSSplitView.didResizeSubviewsNotification, object: window.splitController.splitView,
                                        userInfo: ["NSSplitViewDividerIndex": 0])
        layout()
    }

    // MARK: Rename

    func testReturnSavesTheRename() throws {
        let folder = try makeFolder()
        let editor = try type("Reading", renaming: folder)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(state.nodes[folder]?.title, "Reading")
        XCTAssertNil(sidebar.renamingNodeID)
        XCTAssertEqual(cell(of: folder)?.titleLabel.stringValue, "Reading")
    }

    func testAClickElsewhereSavesTheRename() throws {
        let folder = try makeFolder()
        try type("Elsewhere", renaming: folder)
        window.window?.makeFirstResponder(sidebar.outlineView)
        XCTAssertEqual(state.nodes[folder]?.title, "Elsewhere")
        XCTAssertNil(sidebar.renamingNodeID)
    }

    func testEscapeKeepsTheTitle() throws {
        let folder = try makeFolder()
        let editor = try type("Never", renaming: folder)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(state.nodes[folder]?.title, "Research")
        XCTAssertNil(sidebar.renamingNodeID)
        XCTAssertEqual(cell(of: folder)?.titleLabel.stringValue, "Research")
    }

    /// Sends the outline's double action for `row`, as AppKit does on a double-click's second click.
    private func doubleClick(row: Int) throws {
        let outline = sidebar.outlineView
        let action = try XCTUnwrap(outline.doubleAction, "a double-click has an action of its own")
        outline.clickedRowForTesting = row
        defer { outline.clickedRowForTesting = nil }
        XCTAssertTrue(NSApp.sendAction(action, to: outline.target, from: outline))
    }

    /// A double-click on a folder's or a tab's row renames it in place, as one on the space's name does (the Arc
    /// comparison of pinned tabs and folders); on the New Tab row it does nothing more than its click.
    func testADoubleClickOnARowRenamesIt() async throws {
        let folder = try makeFolder()
        try doubleClick(row: sidebar.row(of: folder))
        XCTAssertEqual(sidebar.renamingNodeID, folder)
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView, "the rename field is editing")
        editor.selectAll(nil)
        editor.insertText("Reading", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(state.nodes[folder]?.title, "Reading")

        let tab = try await openTab("/page/news", title: "Page news")
        try doubleClick(row: sidebar.row(of: tab.nodeID))
        XCTAssertEqual(sidebar.renamingNodeID, tab.nodeID)
        try await saveScreenshot("double-click-rename-tab")
        let tabEditor = try XCTUnwrap(window.window?.firstResponder as? NSTextView)
        tabEditor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(sidebar.renamingNodeID)

        let tabs = sidebar.outlineView.row(forItem: sidebar.item(.section(.temporary)))
        try doubleClick(row: tabs)
        XCTAssertNil(sidebar.renamingNodeID, "the New Tab row has no name to change")
    }

    /// Starting another rename ends the one in progress as a click elsewhere would: its draft goes to its own node.
    func testStartingAnotherRenameSavesTheFirstToItsOwnNode() throws {
        let first = try makeFolder("Research"), second = try makeFolder("Reading")
        try type("Half", renaming: first)
        sidebar.beginRename(second)
        XCTAssertEqual(state.nodes[first]?.title, "Half", "the first rename went to its own node")
        XCTAssertEqual(state.nodes[second]?.title, "Reading", "nothing of it went to the second")
        XCTAssertEqual(sidebar.renamingNodeID, second)
        XCTAssertEqual((window.window?.firstResponder as? NSTextView)?.string, "Reading")
        (window.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    /// Showing the space the window already shows leaves a rename in progress alone.
    func testShowingTheCurrentSpaceKeepsTheRename() async throws {
        // A page, not the blank tab, is selected: selecting a blank tab again gives its address field the keyboard.
        _ = try await openTab("/page/one", title: "Page one")
        let folder = try makeFolder()
        try type("Half", renaming: folder)
        window.show(space: window.spaceID)
        XCTAssertEqual(sidebar.renamingNodeID, folder)
        XCTAssertEqual((window.window?.firstResponder as? NSTextView)?.string, "Half")
        XCTAssertEqual(state.nodes[folder]?.title, "Research")
        (window.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    // MARK: Reloads

    /// A reload asked for while the outline reports a folder it opened itself waits until the report is over,
    /// then runs once.
    func testAReloadDuringAnExpansionReportRunsOnceAfterIt() async throws {
        let folder = try makeFolder()
        try browser.tryPerform([.openTab(url: server.url("/page/inside"), title: "Inside", at: Location(.kept(window.spaceID), parent: folder)),
                                .setFolderExpanded(folder, false)])
        layout()
        let before = sidebar.reloadCount
        let item = sidebar.item(.node(folder))
        // The person opens the folder with the keyboard: the outline expands it, then reports it.
        sidebar.outlineView.expandItem(item)
        XCTAssertEqual(state.nodes[folder]?.isExpanded, true, "the report reached the store")
        XCTAssertEqual(sidebar.reloadCount, before, "the reload the store change asked for waits for the report to end")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(sidebar.reloadCount, before + 1, "and runs once afterwards")
        XCTAssertGreaterThanOrEqual(sidebar.row(of: state.children(ofFolder: folder)[0].id), 0)
    }

    // MARK: Width

    func testAWidthDragIsSavedAfterAPause() async throws {
        let home = window.spaceID
        layout()
        XCTAssertEqual(state.spaces[home]?.settings.sidebarWidth, 250, "a new space's sidebar starts as wide as Arc's")
        dragDivider(to: 230)
        XCTAssertEqual(state.spaces[home]?.settings.sidebarWidth, 250, "not saved while the drag may go on")
        try await wait("the width saved", timeout: 3) { self.state.spaces[home]?.settings.sidebarWidth == 230 }
    }

    /// A width dragged just before the window closes is saved then, and nothing is left to fire once the
    /// window and the browser are gone (the pause's timer used to, and read a browser that no longer existed).
    func testAWidthDraggedJustBeforeTheWindowClosesIsSavedAndNothingFiresLater() async throws {
        let home = window.spaceID
        layout()
        dragDivider(to: 230)
        XCTAssertEqual(state.spaces[home]?.settings.sidebarWidth, SpaceSettings().sidebarWidth, "still waiting for the pause")
        // Another window, opened and closed inside the pause, with the browser quitting right after.
        browser.openWindow(space: home).window?.contentView?.layoutSubtreeIfNeeded()
        try relaunch()
        XCTAssertEqual(state.spaces[home]?.settings.sidebarWidth, 230, "the drag was saved when its window closed")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(window.sidebarWidth, 230, accuracy: 1)
    }

    // MARK: Drop hints

    func testADropHintGoesWhenTheDropIsAccepted() throws {
        let folder = try makeFolder()
        let tab = NodeID()
        try browser.tryPerform([.openTab(id: tab, url: server.url("/page/hint"), title: "Hint", at: Location(.temporary(window.spaceID)))])
        let drag = try dragPasteboard(for: [folder])
        XCTAssertEqual(validateDrop(drag, item: sidebar.item(.section(.temporary)), index: 0), [])
        XCTAssertEqual(sidebar.noticeView.text, "Only tabs can go in the Tabs list.")
        let move = try dragPasteboard(for: [tab])
        XCTAssertTrue(acceptDrop(move, item: sidebar.item(.section(.kept)), index: 0))
        XCTAssertNil(sidebar.noticeView.text, "the hint goes with the drop")
        XCTAssertTrue(state.nodes[tab]?.isKept ?? false)
    }

    // MARK: Random journeys

    /// 10 seeds of 40 random steps: renames typed, saved and abandoned, store commands and tab switches
    /// meanwhile, divider drags, space switches, the width timer, and drags over the other window. After every
    /// step: a rename in progress still has its draft and nothing of it is saved; a saved width belongs to the
    /// space it was dragged in; once a drag ends, no window shows a hint.
    func testRandomEditingJourneysKeepTheInvariants() async throws {
        let home = window.spaceID, away = SpaceID()
        let folders = [NodeID(), NodeID()], tabs = [NodeID(), NodeID()]
        try browser.tryPerform([
            .createSpace(id: away, profileID: window.profileID, name: "Away"),
            .createFolder(id: folders[0], title: "Alpha", at: Location(.kept(home))),
            .createFolder(id: folders[1], title: "Beta", at: Location(.kept(home))),
            .openTab(id: tabs[0], url: server.url("/page/one"), title: "One", at: Location(.temporary(home))),
            .openTab(id: tabs[1], url: server.url("/page/two"), title: "Two", at: Location(.temporary(home))),
        ])
        let other = browser.openWindow(space: home)
        layout()
        let seeds = Int(ProcessInfo.processInfo.environment["LOON_EDITING_SEEDS"] ?? "") ?? 10
        for seed in 0..<seeds {
            var random = SplitMix64(seed: UInt64(seed) &* 6151 &+ 5)
            if window.spaceID != home { window.show(space: home) }
            var draft: (node: NodeID, title: String, text: String)?
            var dragged: (space: SpaceID, width: Double)?
            var dragging = false
            for step in 0..<40 {
                let what: String
                switch random.next(11) {
                case 0:
                    guard draft == nil, window.spaceID == home, let folder = random.pick(folders) else { what = "no rename"; break }
                    sidebar.beginRename(folder)
                    draft = (folder, state.nodes[folder]!.title, state.nodes[folder]!.title)
                    what = "begin rename"
                case 1:
                    guard let current = draft, let editor = window.window?.firstResponder as? NSTextView else { what = "nothing to type"; break }
                    let text = "Name \(seed)-\(step)"
                    editor.selectAll(nil)
                    editor.insertText(text, replacementRange: editor.selectedRange())
                    draft = (current.node, current.title, text)
                    what = "type"
                case 2:
                    guard let current = draft, let editor = window.window?.firstResponder as? NSTextView else { what = "no Return"; break }
                    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                    XCTAssertEqual(state.nodes[current.node]?.title, current.text, "seed \(seed) step \(step): Return saves the draft")
                    draft = nil
                    what = "Return"
                case 3:
                    guard let current = draft, let editor = window.window?.firstResponder as? NSTextView else { what = "no Escape"; break }
                    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                    XCTAssertEqual(state.nodes[current.node]?.title, current.title, "seed \(seed) step \(step): Escape saves nothing")
                    draft = nil
                    what = "Escape"
                case 4:
                    browser.archiveIdleTabs()
                    what = "unrelated command"
                case 5:
                    guard let tab = random.pick(tabs), window.spaceID == home else { what = "no select"; break }
                    window.select(node: tab)
                    // The person's own switch ends a rename as a click on the other row would: saved.
                    if let current = draft, sidebar.renamingNodeID == nil {
                        XCTAssertEqual(state.nodes[current.node]?.title, current.text, "seed \(seed) step \(step): the switch saved the rename")
                        draft = nil
                    }
                    what = "select"
                case 6:
                    let width = Double(200 + 10 * random.next(8))
                    window.splitController.splitView.setPosition(width, ofDividerAt: 0)
                    // The width as the shell reads it when the drag reports itself.
                    dragged = (window.spaceID, SpaceSettings.sidebarWidthRange.clamp(window.sidebarWidth.rounded()))
                    NotificationCenter.default.post(name: NSSplitView.didResizeSubviewsNotification, object: window.splitController.splitView,
                                                    userInfo: ["NSSplitViewDividerIndex": 0])
                    XCTAssertEqual(sidebar.editing.pendingWidth, .init(space: dragged!.space, width: dragged!.width),
                                   "seed \(seed) step \(step): the drag's width is pending with its own space")
                    layout()
                    what = "drag the divider"
                case 7:
                    if let current = draft {
                        // Switching space ends a rename as a click on the space bar does: it is saved. Saving it
                        // redraws the window, which puts the stored width back on the divider.
                        window.window?.makeFirstResponder(sidebar.outlineView)
                        draft = nil
                        XCTAssertEqual(state.nodes[current.node]?.title, current.text, "seed \(seed) step \(step): the switch saved the rename")
                        dragged = sidebar.editing.pendingWidth.map { ($0.space, $0.width) }
                    }
                    window.show(space: window.spaceID == home ? away : home)
                    if let drag = dragged {
                        XCTAssertEqual(window.shownSidebarWidth(state.spaces[drag.space]!.settings.sidebarWidth),
                                       window.shownSidebarWidth(drag.width), accuracy: 1,
                                       "seed \(seed) step \(step): the width went to its own space before the switch")
                        dragged = nil
                    }
                    what = "switch space"
                case 8:
                    sidebar.fireWidthTimer()
                    if let drag = dragged {
                        XCTAssertEqual(window.shownSidebarWidth(state.spaces[drag.space]!.settings.sidebarWidth),
                                       window.shownSidebarWidth(drag.width), accuracy: 1,
                                       "seed \(seed) step \(step): the timer saved the width to its own space")
                        dragged = nil
                    }
                    what = "width timer"
                case 9:
                    let drag = try dragPasteboard(for: [folders[random.next(2)]], from: window)
                    _ = validateDrop(drag, item: other.sidebar.item(.section(.temporary)), index: 0, in: other)
                    dragging = true
                    what = "drag over the other window"
                default:
                    window.sidebar.sidebarDragDidEnd()
                    dragging = false
                    what = "end the drag"
                }
                let label = "seed \(seed) step \(step) (\(what))"
                // A redraw puts the stored width back on the divider, which AppKit reports as a drag too.
                dragged = sidebar.editing.pendingWidth.map { ($0.space, $0.width) }
                if let current = draft {
                    XCTAssertEqual(sidebar.renamingNodeID, current.node, "\(label): the rename goes on")
                    XCTAssertEqual((window.window?.firstResponder as? NSTextView)?.string, current.text, "\(label): with its draft")
                    XCTAssertEqual(state.nodes[current.node]?.title, current.title, "\(label): nothing of it saved yet")
                } else {
                    XCTAssertNil(sidebar.renamingNodeID, "\(label): no rename")
                }
                if !dragging {
                    XCTAssertFalse(window.sidebar.noticeView.isHint && window.sidebar.noticeView.text != nil, "\(label): no hint here")
                    XCTAssertFalse(other.sidebar.noticeView.isHint && other.sidebar.noticeView.text != nil, "\(label): none in the other window")
                }
            }
            if draft != nil, let editor = window.window?.firstResponder as? NSTextView {
                editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            }
            window.sidebar.sidebarDragDidEnd()
        }
        other.close()
    }

    // MARK: Known defects, fixed

    // MARK: D07 An inline rename during an unrelated reload

    func test_D07_unrelatedLibraryReloadKeepsAnInlineRenameInProgress() async throws {
        let folder = NodeID()
        try browser.tryPerform([.createFolder(id: folder, title: "Research", at: Location(.kept(window.spaceID)))])
        window.sidebar.beginRename(folder)
        let editor = try XCTUnwrap(window.window?.firstResponder as? NSTextView, "the rename field is editing")
        editor.selectAll(nil)
        editor.insertText("Half", replacementRange: editor.selectedRange())
        XCTAssertEqual(window.sidebar.renamingNodeID, folder)

        // What the app's ten-minute timer does.
        browser.archiveIdleTabs()
        XCTAssertEqual(browser.state.nodes[folder]?.title, "Research", "D07: nothing typed is saved before Return")
        XCTAssertEqual(window.sidebar.renamingNodeID, folder, "D07: the rename is still in progress")
        XCTAssertEqual((window.window?.firstResponder as? NSTextView)?.string, "Half", "D07: the draft is still in the editor")
        (window.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    // MARK: D08 A sidebar width drag and a quick space switch

    func test_D08_sidebarWidthDragIsSavedForItsSpaceWhenTheSpaceChangesQuickly() async throws {
        let home = window.spaceID, other = SpaceID()
        try browser.tryPerform([.createSpace(id: other, profileID: window.profileID, name: "Other",
                                             settings: SpaceSettings(sidebarWidth: 300))])
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(browser.state.spaces[home]?.settings.sidebarWidth, SpaceSettings().sidebarWidth)
        XCTAssertEqual(window.sidebarWidth, SpaceSettings().sidebarWidth, accuracy: 1)

        // The person drags the divider to 220 (a drag carries the divider index), then switches space at once.
        window.splitController.splitView.setPosition(220, ofDividerAt: 0)
        NotificationCenter.default.post(name: NSSplitView.didResizeSubviewsNotification, object: window.splitController.splitView,
                                        userInfo: ["NSSplitViewDividerIndex": 0])
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.sidebarWidth, 220, accuracy: 1)
        window.show(space: other)
        XCTAssertEqual(window.spaceID, other)
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(browser.state.spaces[home]?.settings.sidebarWidth, 220, "D08: the dragged width is saved for its own space")
        XCTAssertEqual(browser.state.spaces[other]?.settings.sidebarWidth, 300, "D08: the other space keeps its width")
    }

    // MARK: D13 A drop refusal hint in another window

    func test_D13_dropRefusalHintInAnotherWindowClearsWhenTheDragEnds() async throws {
        let folder = NodeID()
        try browser.tryPerform([.createFolder(id: folder, title: "Research", at: Location(.kept(window.spaceID)))])
        let other = browser.openWindow(space: window.spaceID)
        let drag = try dragPasteboard(for: [folder], from: window)
        XCTAssertEqual(validateDrop(drag, item: other.sidebar.item(.section(.temporary)), index: 0, in: other), [])
        XCTAssertEqual(other.sidebar.noticeView.text, "Only tabs can go in the Tabs list.", "the refusal says why")

        // The drag ends somewhere else; its source window hears about it.
        window.sidebar.sidebarDragDidEnd()
        XCTAssertNil(other.sidebar.noticeView.text, "D13: the hint goes away with the drag")
    }
}
