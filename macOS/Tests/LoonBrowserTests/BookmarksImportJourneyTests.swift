// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import CryptoKit
import UniformTypeIdentifiers
import XCTest
@testable import LoonBrowser

/// File > Import Bookmarks… in the hidden browser, for someone switching from another browser: from the menu to the
/// preview, the sidebar and a relaunch, a newer export, an Arc import beside it, and files that are not whole
/// bookmarks files. The files are written the way Chromium's exporter writes them (CRLF, four-space indents); the
/// core tests read one file per browser. Their bookmarks point at the fixture server, so its request log shows
/// whether an import opened any page. Each expectation is typed out by hand from the file.
@MainActor
final class BookmarksImportJourneyTests: ShellTestCase {
    var bookmarksFile: URL!
    var previews: [ArcImportController.Preview] = []
    var state: BrowserState { browser.state }

    override func setUp() async throws {
        try await super.setUp()
        bookmarksFile = dataDirectory.appending(path: "bookmarks_12_10_26.html")
        previews = []
        ArcImportController.chooseFileOverride = { [unowned self] in bookmarksFile }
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

    func link(_ name: String) -> String { server.url("/page/\(name)").absoluteString }

    /// A bookmarks file as Chromium writes it, around `body`'s entries.
    func chromiumFile(_ body: String) -> String {
        """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <!-- This is an automatically generated file.
             It will be read and overwritten.
             DO NOT EDIT! -->
        <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        <TITLE>Bookmarks</TITLE>
        <H1>Bookmarks</H1>
        <DL><p>
        \(body)</DL><p>

        """.replacingOccurrences(of: "\n", with: "\r\n")
    }

    /// The first export: the bookmarks bar with a folder inside and a bookmarklet, and one bookmark outside it.
    var firstExport: String {
        chromiumFile("""
                <DT><H3 ADD_DATE="1765300000" LAST_MODIFIED="1765390000" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
                <DL><p>
                    <DT><A HREF="\(link("news"))" ADD_DATE="1765300100">News &amp; weather</A>
                    <DT><H3 ADD_DATE="1765300200" LAST_MODIFIED="1765300300">Recipes</H3>
                    <DL><p>
                        <DT><A HREF="\(link("soup"))" ADD_DATE="1765300250">Soup</A>
                    </DL><p>
                    <DT><A HREF="javascript:void(document.body.classList.toggle('dark'))" ADD_DATE="1765300400">Dark mode</A>
                </DL><p>
                <DT><A HREF="\(link("other"))" ADD_DATE="1765300500">Other page</A>

            """)
    }

    /// Keeps a dialog's words with the run's screenshots. An alert drawn offscreen loses its text, so its words are
    /// kept instead of its picture.
    func saveText(_ name: String, _ text: String) throws {
        guard let directory = artifactsDirectory() else { return }
        try Data(text.utf8).write(to: directory.appending(path: "\(name).txt"))
    }

    func importBookmarks(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        try Data(text.utf8).write(to: bookmarksFile)
        try performMenu("File", "Import Bookmarks…", file: file, line: line)
    }

    /// The profile's kept tree, depth first, as "depth|kind|title|address".
    func outline() -> [String] {
        var lines: [String] = []
        func walk(_ parent: NodeID?, _ depth: Int) {
            for node in state.children(of: .kept(window.profileID), parent: parent) {
                lines.append("\(depth)|\(node.kind.rawValue)|\(node.title)|\(node.url?.absoluteString ?? "")")
                if node.kind == .folder { walk(node.id, depth + 1) }
            }
        }
        walk(nil, 0)
        return lines
    }

    // MARK: Journeys

    func testImportBookmarksPreviewsThenAddsTheFoldersWithoutOpeningAnyPage() async throws {
        try Data(firstExport.utf8).write(to: bookmarksFile)
        let digest = SHA256.hash(data: try Data(contentsOf: bookmarksFile))
        let before = state, space = window.spaceID, selected = window.selectedNodeID
        let requestsBefore = server.requests.count

        try performMenu("File", "Import Bookmarks…")

        XCTAssertEqual(previews.count, 1)
        let preview = try XCTUnwrap(previews.first)
        XCTAssertEqual(preview.title, "Import 3 bookmarks and 2 folders?")
        let profileName = try XCTUnwrap(before.profiles[window.profileID]?.name)
        XCTAssertTrue(preview.message.hasPrefix(
            "Loon will add 3 bookmarks and 2 folders to the kept tabs of the “\(profileName)” profile, which every space of it shows."), preview.message)
        XCTAssertTrue(preview.message.contains("the bookmarks bar stays a folder rather than becoming Loon favorites"))
        XCTAssertTrue(preview.message.contains("No page opens until you click it."))
        XCTAssertTrue(preview.message.contains("icons, tags, keywords and descriptions are left out"))
        XCTAssertTrue(preview.message.contains("Skipped 1 bookmark that isn’t a web page: “Dark mode” (javascript: link, line 16)."),
                      preview.message)
        XCTAssertTrue(preview.message.contains("There’s no automatic undo: to remove what Loon adds, delete the imported folders and tabs."))
        XCTAssertFalse(preview.message.contains("Arc"), "a bookmarks import says nothing of Arc")
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: 3, folders: 2))

        // The kept tabs show the folders and bookmarks in file order, in the space the window was showing.
        XCTAssertEqual(window.spaceID, space)
        XCTAssertEqual(state.spaces, before.spaces)
        XCTAssertEqual(outline(), [
            "0|folder|Bookmarks bar|",
            "1|tab|News & weather|\(link("news"))",
            "1|folder|Recipes|",
            "2|tab|Soup|\(link("soup"))",
            "0|tab|Other page|\(link("other"))",
        ])
        let imported = state.nodes.values.filter { $0.container == .kept(window.profileID) }
        for node in imported {
            XCTAssertGreaterThanOrEqual(window.sidebar.row(of: node.id), 0, "\(node.title) has a sidebar row")
            XCTAssertNil(browser.liveTabs[node.id], "\(node.title) was not loaded")
        }
        XCTAssertEqual(window.selectedNodeID, selected)
        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Imported 3 bookmarks and 2 folders into your kept tabs, which every space shows. Skipped 1 bookmark that isn’t a web page.")
        // Nothing that was there changed, no page was requested and the file is as it was.
        for (id, node) in before.nodes { XCTAssertEqual(state.nodes[id], node) }
        XCTAssertEqual(state.archive, before.archive)
        XCTAssertEqual(server.requests.count, requestsBefore, "the import requested no page")
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: bookmarksFile)), digest)
        try saveText("bookmarks-import-preview", preview.title + "\n\n" + preview.message)
        try await saveScreenshot("bookmarks-import-sidebar")

        // A relaunch restores the same folders.
        let saved = outline()
        try relaunch()
        XCTAssertEqual(outline(), saved)

        // Importing the same file again adds nothing and says so.
        let afterRelaunch = state
        try performMenu("File", "Import Bookmarks…")
        XCTAssertEqual(ArcImportController.lastOutcome, .nothingToAdd)
        XCTAssertEqual(ArcImportController.lastPreview?.title, "Nothing to import")
        XCTAssertTrue(ArcImportController.lastPreview?.message.hasPrefix(
            "Everything in “bookmarks_12_10_26.html” is already in Loon.") == true)
        XCTAssertEqual(previews.count, 1, "nothing to agree to")
        XCTAssertEqual(state, afterRelaunch)

        // A later export with one more bookmark in Recipes adds only that one, inside the folder already there.
        try importBookmarks(firstExport.replacingOccurrences(
            of: "Soup</A>\r\n",
            with: "Soup</A>\r\n            <DT><A HREF=\"\(link("bread"))\" ADD_DATE=\"1765300600\">Bread</A>\r\n"))
        XCTAssertEqual(previews.count, 2)
        XCTAssertEqual(previews.last?.title, "Import 1 bookmark more?")
        let more = try XCTUnwrap(previews.last?.message)
        XCTAssertTrue(more.hasPrefix(
            "Loon will add 1 bookmark to the kept tabs of the “\(profileName)” profile, next to what an earlier bookmarks import added."), more)
        XCTAssertTrue(more.contains("5 bookmarks and folders from this file are already in Loon and won’t be added again."), more)
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: 1, folders: 0))
        XCTAssertEqual(outline(), [
            "0|folder|Bookmarks bar|",
            "1|tab|News & weather|\(link("news"))",
            "1|folder|Recipes|",
            "2|tab|Soup|\(link("soup"))",
            "2|tab|Bread|\(link("bread"))",
            "0|tab|Other page|\(link("other"))",
        ])
        XCTAssertEqual(Set(state.spaces.keys), Set(before.spaces.keys), "no import makes a space")
        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Imported 1 bookmark into your kept tabs, which every space shows. 5 bookmarks and folders were already in Loon. "
                       + "Skipped 1 bookmark that isn’t a web page.")
        XCTAssertEqual(server.requests.count, requestsBefore, "no import requested a page")
    }

    /// Someone who used Arc and another browser imports both: each file gets its own folders and tabs under its own
    /// IDs, and neither import counts the other's rows as already there or changes them.
    func testArcAndBookmarksImportsKeepTheirOwnRows() throws {
        let arcFile = dataDirectory.appending(path: "Arc Data Export.md")
        try Data("# Bookmarks bar\n- [News & weather](\(link("news")))\n".utf8).write(to: arcFile)
        ArcImportController.chooseFileOverride = { arcFile }
        try performMenu("File", "Import Arc Export File…")
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: 1, folders: 1))
        let arcOutline = ["0|folder|Bookmarks bar|", "1|tab|News & weather|\(link("news"))"]
        XCTAssertEqual(outline(), arcOutline)
        let arcRows = state.nodes.filter { $0.value.container == .kept(window.profileID) }

        ArcImportController.chooseFileOverride = { [unowned self] in bookmarksFile }
        try importBookmarks(firstExport)
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: 3, folders: 2))
        XCTAssertEqual(outline(), arcOutline + [
            "0|folder|Bookmarks bar|",
            "1|tab|News & weather|\(link("news"))",
            "1|folder|Recipes|",
            "2|tab|Soup|\(link("soup"))",
            "0|tab|Other page|\(link("other"))",
        ])
        XCTAssertEqual(state.nodes.filter { arcRows.keys.contains($0.key) }, arcRows, "Arc's rows are as they were")

        // Each import, repeated, still finds everything it added.
        let after = state
        try performMenu("File", "Import Bookmarks…")
        XCTAssertEqual(ArcImportController.lastOutcome, .nothingToAdd)
        ArcImportController.chooseFileOverride = { arcFile }
        try performMenu("File", "Import Arc Export File…")
        XCTAssertEqual(ArcImportController.lastOutcome, .nothingToAdd)
        XCTAssertEqual(state, after)
    }

    func testCancellingThePanelOrThePreviewWritesNothing() throws {
        try Data(firstExport.utf8).write(to: bookmarksFile)
        let before = state

        ArcImportController.chooseFileOverride = { nil }
        try performMenu("File", "Import Bookmarks…")
        XCTAssertEqual(ArcImportController.lastOutcome, .cancelled)
        XCTAssertTrue(previews.isEmpty)

        ArcImportController.chooseFileOverride = { [unowned self] in bookmarksFile }
        ArcImportController.previewHandler = { [unowned self] preview in
            previews.append(preview)
            return false
        }
        try performMenu("File", "Import Bookmarks…")
        XCTAssertEqual(previews.map(\.title), ["Import 3 bookmarks and 2 folders?"])
        XCTAssertEqual(ArcImportController.lastOutcome, .cancelled)
        XCTAssertEqual(state, before)

        // A hidden run with nobody to answer imports nothing either.
        ArcImportController.previewHandler = nil
        try performMenu("File", "Import Bookmarks…")
        XCTAssertEqual(ArcImportController.lastOutcome, .cancelled)
        XCTAssertEqual(state, before)
    }

    /// Files that are not whole bookmarks files, chosen after a good import: each is refused with a plain reason
    /// and the library is left as it was.
    func testAMalformedFileShowsAPlainErrorAndChangesNothing() throws {
        try importBookmarks(firstExport)
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: 3, folders: 2))
        let before = state
        let requestsBefore = server.requests.count
        let suffix = " Nothing was imported. " + ArcImportController.bookmarksPanelMessage
        let cases: [(name: String, data: Data, reason: String)] = [
            ("Arc's Markdown export", Data("# Reading\n- \(link("news"))\n".utf8),
             "It isn’t an exported bookmarks file, which starts with “<!DOCTYPE NETSCAPE-Bookmark-file-1>”." + suffix),
            ("a saved web page", Data("<!DOCTYPE html>\n<html><body><a href=\"\(link("news"))\">News</a></body></html>\n".utf8),
             "It isn’t an exported bookmarks file, which starts with “<!DOCTYPE NETSCAPE-Bookmark-file-1>”." + suffix),
            // Cut off after line 16, the file ends inside the bookmarks bar's list, which starts on line 10.
            ("a file cut short", Data(firstExport.components(separatedBy: "\r\n").prefix(16).joined(separator: "\r\n").utf8),
             "The folder list that starts on line 10 never ends, so the file may have been cut short." + suffix),
            ("a file that is not UTF-8", Data([0x3C, 0x21, 0x44, 0xC3]), "It isn’t UTF-8 text." + suffix),
        ]
        for (name, data, reason) in cases {
            try data.write(to: bookmarksFile)
            try performMenu("File", "Import Bookmarks…")
            XCTAssertEqual(ArcImportController.lastOutcome, .refused(reason), name)
            XCTAssertEqual(ArcImportController.lastInformed?.title, "Loon can’t import “bookmarks_12_10_26.html”", name)
            XCTAssertEqual(ArcImportController.lastInformed?.message, reason, name)
            XCTAssertEqual(state, before, name)
        }
        let refusal = try XCTUnwrap(ArcImportController.lastInformed)
        try saveText("bookmarks-import-refused", refusal.title + "\n\n" + refusal.message)

        try FileManager.default.removeItem(at: bookmarksFile)
        try performMenu("File", "Import Bookmarks…")
        guard case .refused(let missing) = ArcImportController.lastOutcome else { return XCTFail("refused") }
        XCTAssertTrue(missing.hasPrefix("It couldn’t be read ("), missing)
        XCTAssertEqual(previews.count, 1, "no refused file was previewed")
        XCTAssertEqual(state, before)
        XCTAssertEqual(server.requests.count, requestsBefore)
    }

    func testAFileWithoutWebBookmarksHasNothingToImport() throws {
        let before = state
        try importBookmarks(chromiumFile("""
                <DT><A HREF="place:sort=8&maxResults=10" ADD_DATE="1765300000">Most Visited</A>
                <DT><A HREF="chrome://settings/" ADD_DATE="1765300000">Settings</A>

            """))
        XCTAssertEqual(ArcImportController.lastOutcome, .nothingToAdd)
        XCTAssertEqual(ArcImportController.lastPreview, ArcImportController.Preview(
            title: "Nothing to import",
            message: "“bookmarks_12_10_26.html” has no bookmarks of web pages that Loon can import.\n\n"
                + "Skipped 2 bookmarks that aren’t web pages: “Most Visited” (place: link, line 9) and “Settings” (chrome: link, line 10).",
            canImport: false))
        XCTAssertTrue(previews.isEmpty)
        XCTAssertEqual(state, before)
    }

    func testTheImportGoesIntoTheProfileTheWindowShows() throws {
        let otherProfile = ProfileID(), otherSpace = SpaceID()
        browser.perform([.createProfile(id: otherProfile, name: "Work", firstSpaceID: otherSpace)], in: window)
        profileIDs.insert(otherProfile.rawValue)
        window.show(space: otherSpace)
        let firstProfile = try XCTUnwrap(state.profiles.keys.first { $0 != otherProfile })
        let firstSpaces = state.spaces(in: firstProfile)

        try importBookmarks(firstExport)
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: 3, folders: 2))
        XCTAssertEqual(window.profileID, otherProfile)
        XCTAssertEqual(state.spaces[window.spaceID]?.profileID, otherProfile)
        XCTAssertEqual(state.spaces(in: firstProfile), firstSpaces)
        XCTAssertTrue(previews.first?.message.contains("to the kept tabs of the “Work” profile") == true)
    }

    /// The panel File > Import Bookmarks… shows offers only HTML files, the format every browser exports bookmarks in.
    /// (An open panel made in the test process keeps none of its settings, so the settings are read before they are
    /// given to it.)
    func testThePanelAsksForAnExportedHTMLFile() throws {
        let settings = ArcImportController.panelSettings(for: .bookmarks)
        XCTAssertEqual(settings.allowedContentTypes, [.html])
        XCTAssertTrue(try XCTUnwrap(UTType(filenameExtension: "htm")).conforms(to: .html), ".htm files are offered too")
        XCTAssertEqual(settings.title, "Import Bookmarks")
        XCTAssertTrue(settings.message.hasPrefix("Choose the bookmarks file Chrome, Brave, Edge, Vivaldi, Safari or Firefox exported."))
    }
}
