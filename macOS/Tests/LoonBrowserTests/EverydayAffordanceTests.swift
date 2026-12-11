// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Existing features that worked only for people who already knew the way: a hidden sidebar leaves the page the
/// whole window and comes back from its peek, a finished download shows where its file is, and a web app whose address downloads a
/// file says so. Controls are found by identifier, as a person finds them by sight.
@MainActor
final class EverydayAffordanceTests: ShellTestCase {
    private func find(_ identifier: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == identifier { return view }
        for subview in view.subviews { if let found = find(identifier, in: subview) { return found } }
        return nil
    }

    private var root: NSView { window.window!.contentView!.superview! }

    private func setCompact(_ compact: Bool) {
        var settings = window.space.settings
        settings.compactMode = compact
        browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
        root.layoutSubtreeIfNeeded()
    }

    /// With the sidebar hidden nothing stays above the page: no strip, no window buttons' row and no page bar, so
    /// the page reaches every edge of the window, as in Arc (the approved plan matching Arc's hidden sidebar), and the window buttons wait on the sidebar's peek (the
    /// requested hidden state "Nothing": a hidden sidebar leaves no sidebar at all). The peek's sidebar button and the keyboard bring the
    /// sidebar back.
    func testAHiddenSidebarLeavesThePageTheWholeWindow() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        try typeAddress(server.url("/page/two").absoluteString)
        try await waitForLoad(tab, title: "Page two")
        let content = window.content, area = window.pageArea!
        let nsWindow = try XCTUnwrap(window.window)
        let lights = try [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].map {
            try XCTUnwrap(nsWindow.standardWindowButton($0))
        }
        func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: root) }
        // Arc's page card sits 10 pt from the window's top, right and bottom while the sidebar shows.
        let inset: CGFloat = 10

        for compact in [false, true] {
            setCompact(compact)
            let pageFrame = frame(content.webContainer)
            XCTAssertTrue(window.peek.edge.isHidden, "nothing listens for the sidebar while it shows (compact \(compact))")
            XCTAssertEqual(pageFrame.maxY, root.bounds.maxY - inset, accuracy: 1)

            window.sidebarItem.isCollapsed = true
            try await wait("sidebar hidden") { self.window.sidebarItem.isCollapsed }
            root.layoutSubtreeIfNeeded()
            let grid = frame(area.grid)
            XCTAssertEqual(grid, root.bounds, "the page reaches every edge of the window (compact \(compact))")
            XCTAssertEqual(area.grid.layer?.cornerRadius, 0, "the window's own corners round the page (compact \(compact))")
            XCTAssertNotEqual(content.paneHeader?.isHidden, false, "no page bar above a page shown alone (compact \(compact))")
            XCTAssertEqual(frame(content.webContainer), grid, "the page itself starts at the island's top")
            XCTAssertTrue(lights.allSatisfy(\.isHidden), "the window buttons hide with the sidebar (compact \(compact))")
            XCTAssertFalse(window.peek.edge.isHidden, "the window's left edge listens for the pointer")
            try await saveScreenshot("affordance-hidden-sidebar\(compact ? "-compact" : "")")

            // The menu keeps navigating the window with nothing above its page, and the window keeps its title.
            try performMenu("History", "Back")
            try await wait("back to one") { tab.title == "Page one" && !tab.isLoading }
            XCTAssertEqual(nsWindow.title, "Page one")
            try performMenu("History", "Forward")
            try await wait("forward to two") { tab.title == "Page two" && !tab.isLoading }
            XCTAssertEqual(nsWindow.title, "Page two")
            root.layoutSubtreeIfNeeded()

            // In full screen the page still reaches every edge; its window buttons live in the full-screen title bar.
            window.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: nsWindow))
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(frame(area.grid), grid, "full screen keeps the page where it was (compact \(compact))")
            window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: nsWindow))

            // The peek carries the window buttons, and its sidebar button docks the sidebar.
            window.peek.show()
            XCTAssertTrue(lights.allSatisfy { !$0.isHidden }, "the window buttons show on the peek (compact \(compact))")
            XCTAssertEqual(window.sidebar.toggleButton.accessibilityLabel(), "Show Sidebar")
            finishRunLoopTurn()
            window.sidebar.toggleButton.performClick(nil)
            try await wait("sidebar shown") { !self.window.sidebarItem.isCollapsed }
            try await wait("page area settled") {
                self.root.layoutSubtreeIfNeeded()
                return frame(content.webContainer) == pageFrame
            }
            XCTAssertTrue(lights.allSatisfy { !$0.isHidden }, "the window buttons stay with the docked sidebar")
            XCTAssertEqual(window.sidebar.toggleButton.accessibilityLabel(), "Hide Sidebar")
        }
        setCompact(false)

        // The keyboard keeps working: View > Toggle Sidebar, Command-S as in Arc.
        let toggle = try XCTUnwrap(MainMenu.make().item(withTitle: "View")?.submenu?.item(withTitle: "Toggle Sidebar"))
        XCTAssertEqual(toggle.keyEquivalent, "s")
        XCTAssertEqual(toggle.keyEquivalentModifierMask, [.command])
        let toggleAction = try XCTUnwrap(toggle.action)
        for hidden in [true, false] {
            finishRunLoopTurn()
            XCTAssertTrue(NSApp.sendAction(toggleAction, to: window.splitController, from: toggle))
            try await wait("sidebar hidden \(hidden) from the menu") { self.window.sidebarItem.isCollapsed == hidden }
        }
    }

    /// The sidebar's top, where the window buttons and navigation sit, moves the window as a title bar does.
    func testTheSidebarTopMovesTheWindow() throws {
        root.layoutSubtreeIfNeeded()
        let sidebar = window.sidebar.view
        let back = window.sidebar.backButton.convert(window.sidebar.backButton.bounds, to: sidebar)
        let point = NSPoint(x: back.minX - 6, y: back.midY)
        let hit = try XCTUnwrap(sidebar.hitTest(sidebar.convert(point, to: sidebar.superview)))
        XCTAssertTrue(hit.mouseDownCanMoveWindow, "\(hit) beside the navigation moves the window")
        XCTAssertFalse(window.sidebar.backButton.mouseDownCanMoveWindow, "the buttons stay buttons")
    }

    func testAFinishedDownloadShowsWhereItsFileIs() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/download-link").absoluteString)
        try await waitForLoad(tab)
        try await click(elementID: "dl", in: tab)
        let downloads = window.context.downloads
        try await wait("download finished") { downloads.items.first?.state == .finished }
        let tray = window.sidebar.spaceBar.trayButton
        XCTAssertTrue(tray.hasUnseen, "the tray says a file arrived")
        XCTAssertEqual(tray.accessibilityLabel(), "File Library")
        XCTAssertEqual(tray.accessibilityValue() as? String, "new")
        // Resting the pointer on the button shows the file in the recent list.
        let recent = showRecentFiles()
        XCTAssertFalse(tray.hasUnseen, "seeing the list sees the file")
        let row = try XCTUnwrap(recent.view.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? ShelfRowView)
        recent.view.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        root.layoutSubtreeIfNeeded()
        let reveal = row.revealButton
        XCTAssertFalse(reveal.isHidden, "a finished download offers Show in Finder")
        XCTAssertEqual(reveal.accessibilityLabel(), "Show \(row.nameLabel.stringValue) in Finder")
        XCTAssertGreaterThanOrEqual(min(reveal.frame.width, reveal.frame.height), 20)
        XCTAssertTrue(row.bounds.contains(reveal.alignmentRect(forFrame: reveal.frame)), "inside its row")
        XCTAssertFalse(reveal.frame.intersects(row.nameLabel.convert(row.nameLabel.bounds, to: reveal.superview)),
                       "clear of the file name")
        XCTAssertTrue(row.accessibilityLabel()?.hasPrefix("\(row.nameLabel.stringValue), download, 127.0.0.1, Just now, ") == true,
                      row.accessibilityLabel() ?? "no label")

        // Its status and size read at 4.5:1 on the sidebar, in Light and Dark.
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            window.window?.appearance = NSAppearance(named: name)
            root.layoutSubtreeIfNeeded()
            let ink = SidebarChrome.make(appearance: row.effectiveAppearance)
            for label in [row.statusLabel, row.detailsLabel] {
                XCTAssertGreaterThanOrEqual(ink.contrast(of: label.textColor ?? .clear), 4.5, "\(name.rawValue): “\(label.stringValue)”")
            }
            try await saveScreenshot("affordance-download-\(name == .aqua ? "light" : "dark")")
        }
        window.window?.appearance = nil

        // The button and a double-click show and open the file (Finder and the opening app are not called in tests).
        var revealed: [URL] = [], opened: [URL] = []
        ShelfController.revealOverride = { revealed.append($0) }
        ShelfController.openOverride = { opened.append($0) }
        defer { ShelfController.revealOverride = nil; ShelfController.openOverride = nil }
        reveal.performClick(nil)
        let file = try XCTUnwrap(downloads.items.first?.destination)
        XCTAssertEqual(revealed, [file])
        recent.openSelected()
        XCTAssertEqual(opened, [file])

        // A file moved away keeps its line but offers nothing to open or show.
        try FileManager.default.removeItem(at: file)
        recent.reload()
        let gone = try XCTUnwrap(recent.view.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? ShelfRowView)
        XCTAssertEqual(gone.statusLabel.stringValue, "Moved or deleted")
        XCTAssertTrue(gone.revealButton.isHidden)
        recent.openSelected()
        XCTAssertEqual(opened, [file], "nothing to open")
        XCTAssertFalse(recent.menu(for: try XCTUnwrap(recent.selectedItem)).items[0].isEnabled)
        recent.view.cancelOperation(nil)
        XCTAssertFalse(recent.isOpen, "Escape puts the list away")
    }

    func testAFavoriteSaysWhereItShowsWithoutRepeatingItself() throws {
        browser.perform([.openTab(id: NodeID(), url: URL(string: "https://mail.example/")!, title: "Mail",
                                  at: Location(.favorites(window.profileID)))], in: window)
        let entry = try XCTUnwrap(CommandBarSearch.entries(in: browser.state, profile: window.profileID, currentSpace: window.spaceID)
            .first { $0.title == "Mail" })
        XCTAssertEqual(entry.kind, .favorite)
        XCTAssertEqual(entry.detail, "Favorite · every space")
    }

    func testAWebAppWhoseAddressDownloadsSaysSo() async throws {
        let id = NodeID()
        try browser.tryPerform([.addWebApp(id: id, url: server.url("/file?name=statement.pdf"), title: "Statements", displayMode: .tab,
                                           at: Location(.kept(window.spaceID), index: 0))])
        window.select(node: id)
        let downloads = window.context.downloads
        try await wait("download finished") { downloads.items.first?.state == .finished }
        try await wait("address forgotten") { BrowserTab.isBlankURL(self.browser.state.nodes[id]?.url) }
        let start = window.content.startView
        XCTAssertFalse(start.isHidden)
        XCTAssertEqual(start.titleLabel.stringValue, "Statements")
        XCTAssertFalse(start.hintLabel.stringValue.contains("Type an address"), "no new-tab hint for a web app")
        XCTAssertTrue(start.hintLabel.stringValue.contains("download"), start.hintLabel.stringValue)
        XCTAssertTrue(start.hintLabel.stringValue.contains("Go to Home Page"), start.hintLabel.stringValue)
    }
}
