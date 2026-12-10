// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// One click brings Arc over from Arc's own folder (the one-click Arc import asked for when Loon set out to replace
/// Arc): the sidebar's one-time offer, File > Import from Arc and the launcher, the summary and its Undo, in the
/// hidden browser. The Arc folder is invented, written inside the test's own library folder; its links point at the
/// fixture server, whose request log shows that the import opened no page.
@MainActor
final class ArcFolderImportTests: ShellTestCase {
    override var startsWithBlankTab: Bool { false }
    override var arcDirectory: URL? { dataDirectory.appending(path: "Arc", directoryHint: .isDirectory) }

    override func tearDown() async throws {
        ArcImportController.chooseArcFolderOverride = nil
        ArcImportController.savingRetryDelay = .seconds(1)
        try await super.tearDown()
    }

    func tab(_ id: String, _ path: String, _ title: String, custom: String? = nil) -> [String: Any] {
        ["id": id, "title": custom ?? NSNull(), "childrenIds": [String](),
         "data": ["tab": ["savedURL": server.url("/page/\(path)").absoluteString, "savedTitle": title, "timeLastActiveAt": 790_000_000.0]]]
    }

    /// Two profiles, three spaces, favorites, a folder, Today tabs, an easel and an archived tab.
    func writeArcFolder(extraPinned: [[String: Any]] = []) throws {
        let work: [String: Any] = ["custom": ["_0": ["directoryBasename": "Profile 1"]]]
        let spaces: [[String: Any]] = [
            ["id": "S1", "title": "Home", "profile": ["default": true], "containerIDs": ["pinned", "P1", "unpinned", "U1"],
             "customInfo": ["iconType": ["emoji_v2": "🏠"]]],
            ["id": "S2", "title": "Reading", "profile": ["default": true],
             "newContainerIDs": [["pinned": [String: Any]()], "P2", ["unpinned": [String: Any]()], "U2"]],
            ["id": "S3", "title": "Clients", "profile": work, "containerIDs": ["pinned", "P3", "unpinned", "U3"]],
        ]
        var items: [[String: Any]] = [
            ["id": "P1", "childrenIds": ["F1", "E1"] + extraPinned.map { $0["id"] as! String },
             "data": ["itemContainer": ["containerType": ["spaceItems": ["_0": "S1"]]]]],
            ["id": "F1", "title": "Projects", "childrenIds": ["T1"], "data": ["list": [String: Any]()]],
            tab("T1", "arc-docs", "Docs page", custom: "Docs"),
            ["id": "E1", "title": "Board", "childrenIds": [String](), "data": ["easel": [String: Any]()]],
            ["id": "U1", "childrenIds": ["T2"], "data": ["itemContainer": [String: Any]()]],
            tab("T2", "arc-inbox", "Inbox"),
            ["id": "P2", "childrenIds": ["T3"], "data": ["itemContainer": [String: Any]()]],
            tab("T3", "arc-news", "News"),
            ["id": "U2", "childrenIds": [String](), "data": ["itemContainer": [String: Any]()]],
            ["id": "P3", "childrenIds": ["T4"], "data": ["itemContainer": [String: Any]()]],
            tab("T4", "arc-board", "Board"),
            ["id": "U3", "childrenIds": [String](), "data": ["itemContainer": [String: Any]()]],
            ["id": "FD", "childrenIds": ["T5"], "data": ["itemContainer": [String: Any]()]],
            tab("T5", "arc-music", "Music"),
            ["id": "FW", "childrenIds": ["T6"], "data": ["itemContainer": [String: Any]()]],
            tab("T6", "arc-tracker", "Tracker"),
        ]
        items += extraPinned
        func alternating(_ objects: [[String: Any]]) -> [Any] { objects.flatMap { [$0["id"]!, $0] } }
        let sidebar: [String: Any] = ["sidebar": ["containers": [
            ["global": [String: Any]()],
            ["spaces": alternating(spaces), "items": alternating(items), "topAppsContainerIDs": [["default": true], "FD", work, "FW"]],
        ]]]
        let folder = try XCTUnwrap(arcDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "User Data"), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: sidebar).write(to: folder.appending(path: "StorableSidebar.json"))
        let archived = tab("A1", "arc-closed", "Closed")
        try JSONSerialization.data(withJSONObject: ["items": ["A1", ["reason": "manual", "archivedAt": 790_000_000.0,
                                                                     "source": ["space": ["_0": "S2"]], "sidebarItem": archived]]])
            .write(to: folder.appending(path: "StorableArchiveItems.json"))
        try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": ["Profile 1": ["name": "Work"]]]])
            .write(to: folder.appending(path: "User Data/Local State"))
    }

    func titles(_ container: Container) -> [String] {
        var lines: [String] = []
        func walk(_ parent: NodeID?, _ depth: Int) {
            for node in browser.state.children(of: container, parent: parent) {
                lines.append(String(repeating: "  ", count: depth) + node.displayTitle)
                if node.kind == .folder { walk(node.id, depth + 1) }
            }
        }
        walk(nil, 0)
        return lines
    }

    func waitForOutcome() async throws -> ArcImportController.FolderOutcome {
        try await wait("the Arc import to finish") { ArcImportController.lastFolderOutcome != nil }
        return try XCTUnwrap(ArcImportController.lastFolderOutcome)
    }

    func resetOutcome() { ArcImportController.resetForTesting() }

    // MARK: The offer

    func testTheOfferShowsOnceAndStaysDismissedAcrossARelaunch() async throws {
        XCTAssertNil(window.sidebar.noticeView.text, "no offer without Arc's sidebar file")
        try writeArcFolder()
        try relaunch()
        XCTAssertEqual(window.sidebar.noticeView.text, "Bring over your Arc spaces, tabs and favorites")
        XCTAssertEqual(window.sidebar.noticeView.choiceTitles, ["Bring Over", "Not Now"])
        let second = browser.openWindow()
        XCTAssertNil(second.sidebar.noticeView.text, "one window shows the offer at a time")

        XCTAssertTrue(window.sidebar.noticeView.choose("Not Now"))
        XCTAssertNil(window.sidebar.noticeView.text)
        XCTAssertTrue(browser.store.answeredArcOffer)
        try relaunch()
        XCTAssertNil(window.sidebar.noticeView.text, "a dismissed offer does not come back")
        XCTAssertEqual(browser.state.profiles.count, 1, "Not Now imports nothing")
    }

    func testBringOverImportsAndTheOfferNeverReturns() async throws {
        try writeArcFolder()
        try relaunch()
        resetOutcome()
        let requests = server.requests.count
        XCTAssertTrue(window.sidebar.noticeView.choose("Bring Over"))
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        XCTAssertEqual(server.requests.count, requests, "no page was loaded")
        try relaunch()
        XCTAssertNotEqual(window.sidebar.noticeView.text, ArcImportController.offerText)
    }

    // MARK: File > Import from Arc

    func testFileMenuBringsProfilesSpacesAndItemsOverWithASummaryAndUndo() async throws {
        try writeArcFolder()
        resetOutcome()
        let home = window.profileID
        let before = browser.state
        let requests = server.requests.count

        try performMenu("File", "Import from Arc")
        let outcome = try await waitForOutcome()
        guard case .imported(let counts) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(counts.spaces, 3)
        XCTAssertEqual(server.requests.count, requests, "no page was loaded")

        let state = browser.state
        // The space strip lists the new spaces after the profile's own, and the first imported one shows.
        XCTAssertEqual(state.spaces(in: home).map(\.name), before.spaces(in: home).map(\.name) + ["Home", "Reading"])
        XCTAssertEqual(state.spaces[window.spaceID]?.name, "Home")
        XCTAssertEqual(state.spaces[window.spaceID]?.icon, "🏠")
        XCTAssertEqual(titles(.kept(window.spaceID)), ["Projects", "  Docs"])
        XCTAssertEqual(titles(.temporary(window.spaceID)), ["Inbox"])
        XCTAssertEqual(titles(.favorites(home)), ["Music"])
        XCTAssertEqual(state.archiveEntries(in: home).map(\.title), ["Closed"])
        // Arc's other profile is a Loon profile, in File > Profiles.
        profileIDs.formUnion(state.profiles.keys.map(\.rawValue))
        let work = try XCTUnwrap(state.orderedProfiles.last)
        XCTAssertEqual(work.name, "Work")
        XCTAssertEqual(state.spaces(in: work.id).map(\.name), ["Clients"])
        XCTAssertEqual(titles(.favorites(work.id)), ["Tracker"])
        let menu = try XCTUnwrap(MainMenu.make().item(withTitle: "File")?.submenu?.item(withTitle: "Profiles")?.submenu as? WindowMenu)
        menu.rebuild(for: window)
        XCTAssertTrue(menu.items.map(\.title).contains("Work"))

        let notice = try XCTUnwrap(window.sidebar.noticeView.text)
        XCTAssertEqual(notice, "Brought over 1 profile, 3 spaces, 2 favorites, 4 tabs and 1 folder, and 1 archived tab from Arc. "
                       + "Skipped 1 easel. Save easels in Arc with Library > Easels > Export All Easels.")
        XCTAssertEqual(window.sidebar.noticeView.actionTitle, "Undo")

        // Undo takes back everything in one change, and the window shows the space it showed before.
        window.sidebar.noticeView.actionButton.performClick(nil)
        XCTAssertEqual(browser.state.profiles, before.profiles)
        XCTAssertEqual(browser.state.spaces, before.spaces)
        XCTAssertEqual(browser.state.nodes, before.nodes)
        XCTAssertEqual(browser.state.archive, before.archive)
        XCTAssertEqual(window.spaceID, before.selectedSpaceID)
        XCTAssertTrue(window.sidebar.noticeView.text?.hasPrefix("Removed what Loon brought over from Arc.") == true)
    }

    func testImportingAgainAddsOnlyWhatIsNewAndSaysSo() async throws {
        try writeArcFolder()
        resetOutcome()
        try performMenu("File", "Import from Arc")
        _ = try await waitForOutcome()
        let imported = browser.state

        resetOutcome()
        try performMenu("File", "Import from Arc")
        let again = try await waitForOutcome()
        XCTAssertEqual(again, .nothingNew)
        XCTAssertEqual(window.sidebar.noticeView.text, "Everything in Arc’s sidebar is already in Loon.")
        XCTAssertEqual(browser.state.nodes, imported.nodes)

        try writeArcFolder(extraPinned: [tab("T9", "arc-new", "New")])
        resetOutcome()
        try performMenu("File", "Import from Arc")
        guard case .imported(let counts) = try await waitForOutcome() else { return XCTFail("imported") }
        XCTAssertEqual(counts.pinnedTabs, 1)
        XCTAssertEqual(counts.alreadyImported, 8)
        // The library's own first space is also called "Home"; the imported one comes after it.
        let home = try XCTUnwrap(browser.state.spaces(in: window.profileID).last { $0.name == "Home" })
        XCTAssertEqual(titles(.kept(home.id)), ["Projects", "  Docs", "New"])
    }

    func testTheLauncherCommandImports() async throws {
        try writeArcFolder()
        resetOutcome()
        XCTAssertTrue(window.launcherCommands.contains(.importFromArc))
        window.perform(.importFromArc)
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        XCTAssertEqual(browser.state.profiles.count, 2)
    }

    func testASidebarArcIsSavingIsReadAgainOnceThenRefused() async throws {
        try writeArcFolder()
        ArcImportController.savingRetryDelay = .milliseconds(10)
        let file = try XCTUnwrap(arcDirectory).appending(path: "StorableSidebar.json")
        let whole = try Data(contentsOf: file)
        try whole.prefix(whole.count / 2).write(to: file)
        resetOutcome()
        let before = browser.state
        try performMenu("File", "Import from Arc")
        let outcome = try await waitForOutcome()
        XCTAssertEqual(outcome, .refused("Arc is saving its sidebar; try again in a moment."))
        XCTAssertEqual(browser.state, before)
        XCTAssertEqual(window.sidebar.noticeView.text, "Arc is saving its sidebar; try again in a moment.")
    }

    func testWithoutArcsFolderTheImportPointsToTheExportFile() async throws {
        resetOutcome()
        try performMenu("File", "Import from Arc")
        guard case .refused(let text) = try await waitForOutcome() else { return XCTFail("refused") }
        XCTAssertTrue(text.contains("isn’t on this Mac"), text)
        XCTAssertEqual(browser.state.profiles.count, 1)
    }

    // MARK: Never the person's own Arc folder

    /// A library a test or a check opens never reaches the person's Arc folder: only a launch on the person's own
    /// library, or one naming `--arc-dir`, has one.
    func testOnlyThePersonsOwnLibraryHasAnArcFolder() throws {
        let home = URL(filePath: "/Users/example", directoryHint: .isDirectory)
        let defaults = LaunchOptions.defaults(home: home)
        XCTAssertEqual(defaults.arcDirectory?.path(percentEncoded: false), "/Users/example/Library/Application Support/Arc/")
        XCTAssertEqual(try LaunchOptions.parse([], defaults: defaults).arcDirectory, defaults.arcDirectory)
        XCTAssertNil(try LaunchOptions.parse(["--data-dir", "/tmp/loon-check"], defaults: defaults).arcDirectory)
        XCTAssertNil(try LaunchOptions.parse(["--background-check", "/tmp/r.json", "--data-dir", "/tmp/loon-check"],
                                             defaults: defaults).arcDirectory)
        XCTAssertEqual(try LaunchOptions.parse(["--data-dir", "/tmp/loon-check", "--arc-dir", "/tmp/arc-fixture"], defaults: defaults)
            .arcDirectory?.path(percentEncoded: false), "/tmp/arc-fixture")
        let plain = try BrowserApplication(dataDirectory: dataDirectory.appending(path: "other"), downloadsDirectory: downloadsDirectory,
                                           hidden: true)
        XCTAssertNil(plain.arcDirectory)
        profileIDs.formUnion(plain.state.profiles.keys.map(\.rawValue))
        plain.shutDown()
        XCTAssertFalse(try XCTUnwrap(arcDirectory).path(percentEncoded: false)
            .hasPrefix(FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Arc").path(percentEncoded: false)))
    }
}
