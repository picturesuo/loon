// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The owner asked for icons that move with what they stand for: "folders opening when you open" them and "spaces
/// moving when you open them".
@MainActor
final class IconMotionTests: ShellTestCase {
    var sidebar: SidebarViewController { window.sidebar }

    override func tearDown() async throws {
        ShelfController.reduceMotionOverride = nil
        try await super.tearDown()
    }

    func picture(of view: NSView) throws -> Data {
        view.window?.contentView?.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try XCTUnwrap(rep.tiffRepresentation)
    }

    func folderIcon(_ id: NodeID) throws -> NSImageView { try XCTUnwrap(cell(of: id)).icon }

    func testAFolderTipsOpenAsItOpensAndShutAsItCloses() async throws {
        ShelfController.reduceMotionOverride = false
        let folder = NodeID(), space = window.spaceID
        try browser.tryPerform([
            .createFolder(id: folder, title: "Reading", at: Location(.kept(space))),
            .openTab(id: NodeID(), url: server.url("/page/a"), title: "Page a", at: Location(.kept(space), parent: folder)),
            .setFolderExpanded(folder, false),
        ])
        let shut = try picture(of: folderIcon(folder))
        XCTAssertNil(try XCTUnwrap(cell(of: folder)).folderMotion, "a folder shown as it was does not move")

        window.setFolder(folder, expanded: true)
        XCTAssertEqual(try XCTUnwrap(cell(of: folder)).folderMotion?.opening, true, "opening the folder sets its front moving")
        try await wait("the front to come to rest") { cell(of: folder)?.folderMotion == nil }
        let open = try picture(of: folderIcon(folder))
        XCTAssertNotEqual(open, shut, "an open folder is drawn open")
        XCTAssertEqual(try folderIcon(folder).image?.accessibilityDescription, "Open folder")

        sidebar.reload()
        XCTAssertNil(try XCTUnwrap(cell(of: folder)).folderMotion, "drawing the sidebar again does not move it again")

        window.setFolder(folder, expanded: false)
        XCTAssertEqual(try XCTUnwrap(cell(of: folder)).folderMotion?.opening, false, "closing it tips its front shut")
        try await wait("the front to come to rest") { cell(of: folder)?.folderMotion == nil }
        XCTAssertEqual(try picture(of: folderIcon(folder)), shut, "shut again, it is drawn as it was")

        ShelfController.reduceMotionOverride = true
        window.setFolder(folder, expanded: true)
        XCTAssertNil(try XCTUnwrap(cell(of: folder)).folderMotion, "with Reduce Motion it opens without moving")
        XCTAssertEqual(try picture(of: folderIcon(folder)), open)
    }

    func testOpeningASpaceHopsItsIconAndNoOtherOne() async throws {
        ShelfController.reduceMotionOverride = false
        let home = window.spaceID, research = SpaceID(), garden = SpaceID()
        try browser.tryPerform([
            .createSpace(id: research, profileID: window.profileID, name: "Research", icon: "book"),
            .createSpace(id: garden, profileID: window.profileID, name: "Garden", icon: "leaf"),
        ])
        let bar = sidebar.spaceBar
        func chip(_ space: SpaceID) throws -> SpaceChip { try XCTUnwrap(bar.chips.first { $0.spaceID == space }) }
        XCTAssertNil(try chip(home).hopStart, "the space shown as the buttons are made does not hop")

        window.show(space: research)
        XCTAssertNotNil(try chip(research).hopStart, "the opened space's icon hops")
        XCTAssertNil(try chip(home).hopStart)
        XCTAssertNil(try chip(garden).hopStart)
        try await wait("the hop to end") { (try? chip(research).hopStart) == nil }
        XCTAssertEqual(try chip(research).hopOffset, 0)
        let rest = try picture(of: chip(research))
        bar.reload()
        XCTAssertNil(try chip(research).hopStart, "drawing the bar again does not hop again")
        XCTAssertEqual(try picture(of: chip(research)), rest, "after the hop the icon is back in its place")

        window.show(space: garden)
        XCTAssertNotNil(try chip(garden).hopStart)
        XCTAssertNil(try chip(research).hopStart, "the space left does not hop")

        ShelfController.reduceMotionOverride = true
        window.show(space: home)
        XCTAssertNil(try chip(home).hopStart, "with Reduce Motion the space opens without a hop")
    }
}
