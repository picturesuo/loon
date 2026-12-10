// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import CryptoKit
import XCTest
@testable import LoonBrowser

/// File > Import Arc Export File… in the hidden browser, from the menu to the sidebar and a relaunch. The
/// export file is synthetic (Arc publishes no exact layout); its links point at the fixture server,
/// so its request log shows whether the import opened any page.
@MainActor
final class ArcImportFlowTests: ShellTestCase {
    var exportFile: URL!
    var previews: [ArcImportController.Preview] = []

    override func setUp() async throws {
        try await super.setUp()
        exportFile = dataDirectory.appending(path: "Arc Data Export.md")
        previews = []
        ArcImportController.chooseFileOverride = { [unowned self] in exportFile }
        ArcImportController.previewHandler = { [unowned self] preview in
            previews.append(preview)
            return true
        }
    }

    override func tearDown() async throws {
        ArcImportController.chooseFileOverride = nil
        ArcImportController.previewHandler = nil
        try await super.tearDown()
    }

    func writeExport(_ text: String) throws { try Data(text.utf8).write(to: exportFile) }

    /// Every node in a space's kept tree, depth first, as "depth|kind|title|url".
    func outline(of space: SpaceID) -> [String] {
        var lines: [String] = []
        func walk(_ parent: NodeID?, _ depth: Int) {
            for node in browser.state.children(of: .kept(space), parent: parent) {
                lines.append("\(depth)|\(node.kind.rawValue)|\(node.title)|\(node.url?.absoluteString ?? "")")
                if node.kind == .folder { walk(node.id, depth + 1) }
            }
        }
        walk(nil, 0)
        return lines
    }

    func testImportFromArcPreviewsThenAddsTheOutlineWithoutOpeningAnyPage() async throws {
        let a = server.url("/page/arc-a"), b = server.url("/page/arc-b"), c = server.url("/page/arc-c")
        try writeExport("""
            # Personal
            ## Favorites
            - \(a)
            - [Reading list](\(b))
            - mailto:someone@example.test
            ## Projects
            A note that is not a link.
            - <\(c)>

            """)
        let digest = SHA256.hash(data: try Data(contentsOf: exportFile))
        let before = browser.state
        let requestsBefore = server.requests.count

        try performMenu("File", "Import Arc Export File…")

        XCTAssertEqual(previews.count, 1)
        let preview = try XCTUnwrap(previews.first)
        XCTAssertEqual(preview.title, "Import 3 links and 3 folders from Arc?")
        let profileName = try XCTUnwrap(before.profiles[window.profileID]?.name)
        XCTAssertTrue(preview.message.hasPrefix(
            "Loon will add 3 links and 3 folders to a new space named “Arc” in the “\(profileName)” profile."), preview.message)
        XCTAssertTrue(preview.message.contains("a Favorites section stays a folder rather than becoming Loon favorites"))
        XCTAssertTrue(preview.message.contains("No page opens until you click it."))
        XCTAssertTrue(preview.message.contains("passwords, history, cookies, sign-ins, Easels and Boosts aren’t in it"))
        XCTAssertTrue(preview.message.contains("Skipped 2 lines that aren’t web links: line 5 (mailto: link) and line 7 (text)."),
                      preview.message)
        XCTAssertTrue(preview.message.contains("Arc doesn’t publish this file’s exact layout"))
        XCTAssertTrue(preview.message.contains("There’s no automatic undo: to remove what Loon adds, delete the imported folders and tabs where they are."))
        XCTAssertFalse(preview.message.lowercased().contains("one click"))
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: 3, folders: 3))

        // The window shows the new space, last in its profile, with the outline in file order.
        let space = try XCTUnwrap(browser.state.spaces[window.spaceID])
        XCTAssertEqual(space.name, "Arc")
        XCTAssertNil(before.spaces[space.id])
        XCTAssertEqual(space.position, before.spaces(in: window.profileID).count)
        XCTAssertEqual(outline(of: space.id), [
            "0|folder|Personal|",
            "1|folder|Favorites|",
            "2|tab||\(a.absoluteString)",
            "2|tab|Reading list|\(b.absoluteString)",
            "1|folder|Projects|",
            "2|tab||\(c.absoluteString)",
        ])
        let imported = browser.state.nodes.values.filter { $0.container == .kept(space.id) }
        for node in imported {
            XCTAssertGreaterThanOrEqual(window.sidebar.row(of: node.id), 0, "\(node.title) has a sidebar row")
            XCTAssertNil(browser.liveTabs[node.id], "\(node.title) was not loaded")
        }
        XCTAssertNil(window.selectedNodeID)
        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Imported 3 links and 3 folders from Arc into “Arc”. Skipped 2 lines that aren’t web links.")
        // Nothing outside the new space changed, no page was requested and the file is as it was.
        // (Showing another space drops the window's untouched blank tab, as any space switch does.)
        for (id, node) in before.nodes where !BrowserTab.isBlankURL(node.url) { XCTAssertEqual(browser.state.nodes[id], node) }
        XCTAssertEqual(browser.state.archive, before.archive)
        for (id, other) in before.spaces { XCTAssertEqual(browser.state.spaces[id]?.name, other.name) }
        XCTAssertEqual(server.requests.count, requestsBefore, "the import requested no page")
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: exportFile)), digest)
        let alert = ArcImportController.alert(for: preview)
        alert.layout()
        try saveViewScreenshot("arc-import-preview", view: try XCTUnwrap(alert.window.contentView))
        try await saveScreenshot("arc-import-sidebar")
        try await saveScreenshot("arc-import-sidebar-dark", appearance: .darkAqua)

        // A relaunch restores the same organization.
        let saved = outline(of: space.id)
        try relaunch()
        XCTAssertEqual(outline(of: space.id), saved)
        XCTAssertEqual(browser.state.spaces[space.id]?.name, "Arc")

        // Importing the same file again adds nothing and says so.
        let afterRelaunch = browser.state
        try performMenu("File", "Import Arc Export File…")
        XCTAssertEqual(ArcImportController.lastOutcome, .nothingToAdd)
        XCTAssertEqual(ArcImportController.lastPreview?.title, "Nothing to import")
        XCTAssertTrue(ArcImportController.lastPreview?.message.hasPrefix("Everything in “Arc Data Export.md” is already in Loon.") == true)
        XCTAssertEqual(previews.count, 1, "nothing to agree to")
        XCTAssertEqual(browser.state, afterRelaunch)
        XCTAssertEqual(server.requests.count, requestsBefore)
    }

    func testCancellingThePanelOrThePreviewWritesNothing() throws {
        try writeExport("# Space\n- https://example.test/one\n")
        let before = browser.state

        ArcImportController.chooseFileOverride = { nil }
        try performMenu("File", "Import Arc Export File…")
        XCTAssertEqual(ArcImportController.lastOutcome, .cancelled)
        XCTAssertTrue(previews.isEmpty)

        ArcImportController.chooseFileOverride = { [unowned self] in exportFile }
        ArcImportController.previewHandler = { [unowned self] preview in
            previews.append(preview)
            return false
        }
        try performMenu("File", "Import Arc Export File…")
        XCTAssertEqual(previews.map(\.title), ["Import 1 link and 1 folder from Arc?"])
        XCTAssertEqual(ArcImportController.lastOutcome, .cancelled)
        XCTAssertEqual(browser.state, before)

        // A hidden run with nobody to answer imports nothing either.
        ArcImportController.previewHandler = nil
        try performMenu("File", "Import Arc Export File…")
        XCTAssertEqual(ArcImportController.lastOutcome, .cancelled)
        XCTAssertEqual(browser.state, before)
    }

    func testARefusedOrUnreadableFileWritesNothingAndSaysWhy() throws {
        let before = browser.state
        try writeExport("# Space\n```\n- https://example.test/one\n```\n")
        try performMenu("File", "Import Arc Export File…")
        guard case .refused(let reason) = ArcImportController.lastOutcome else {
            return XCTFail("refused, not \(String(describing: ArcImportController.lastOutcome))")
        }
        XCTAssertTrue(reason.hasPrefix("Line 2 starts a code block, which a list of links doesn’t have. Nothing was imported."), reason)
        XCTAssertTrue(reason.hasSuffix(ArcImportController.panelMessage))

        try Data([0x23, 0x20, 0xC3]).write(to: exportFile)
        try performMenu("File", "Import Arc Export File…")
        XCTAssertEqual(ArcImportController.lastOutcome,
                       .refused("It isn’t UTF-8 text. Nothing was imported. " + ArcImportController.panelMessage))

        try FileManager.default.removeItem(at: exportFile)
        try performMenu("File", "Import Arc Export File…")
        guard case .refused(let missing) = ArcImportController.lastOutcome else { return XCTFail("refused") }
        XCTAssertTrue(missing.hasPrefix("It couldn’t be read ("), missing)
        XCTAssertTrue(previews.isEmpty)
        XCTAssertEqual(browser.state, before)
    }

    func testAFileWithoutWebLinksHasNothingToImport() throws {
        try writeExport("# Space\n- javascript:alert(1)\n- file:///etc/hosts\n")
        let before = browser.state
        try performMenu("File", "Import Arc Export File…")
        XCTAssertEqual(ArcImportController.lastOutcome, .nothingToAdd)
        XCTAssertEqual(ArcImportController.lastPreview, ArcImportController.Preview(
            title: "Nothing to import",
            message: "“Arc Data Export.md” has no web links Loon can import.\n\nSkipped 2 lines that aren’t web links: line 2 (javascript: link) and line 3 (file: link).",
            canImport: false))
        XCTAssertTrue(previews.isEmpty)
        XCTAssertEqual(browser.state, before)
    }

    func testTheImportGoesIntoTheProfileTheWindowShows() throws {
        let otherProfile = ProfileID(), otherSpace = SpaceID()
        browser.perform([.createProfile(id: otherProfile, name: "Work", firstSpaceID: otherSpace)], in: window)
        profileIDs.insert(otherProfile.rawValue)
        window.show(space: otherSpace)
        let firstProfile = try XCTUnwrap(browser.state.profiles.keys.first { $0 != otherProfile })
        let firstSpaces = browser.state.spaces(in: firstProfile)
        try writeExport("- https://example.test/one\n")

        try performMenu("File", "Import Arc Export File…")
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: 1, folders: 0))
        XCTAssertEqual(window.profileID, otherProfile)
        XCTAssertEqual(browser.state.spaces[window.spaceID]?.profileID, otherProfile)
        XCTAssertEqual(browser.state.spaces(in: firstProfile), firstSpaces)
        XCTAssertTrue(previews.first?.message.contains("in the “Work” profile") == true)
    }
}
