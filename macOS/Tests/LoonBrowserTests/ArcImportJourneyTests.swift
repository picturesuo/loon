// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// What a person migrating from Arc does after the first import, in the hidden browser: importing into a
/// library that already has live pages, settling in (renaming, moving, deleting, closing) and importing a
/// newer export, moving an imported folder to another profile, changes between the preview and Import,
/// and refused files between good ones. Each expectation is written out by hand from the export, not
/// computed the way the import computes it, and every notice is checked against what actually changed.
/// The exports are synthetic: Arc publishes no exact layout. Their links point at the fixture server, so
/// its request log shows whether an import opened any page.
@MainActor
final class ArcImportJourneyTests: ShellTestCase {
    var exportFile: URL!
    var previews: [ArcImportController.Preview] = []
    /// Runs inside the preview, before the answer; then the answer is Import.
    var duringPreview: (() -> Void)?
    var state: BrowserState { browser.state }

    override func setUp() async throws {
        try await super.setUp()
        exportFile = dataDirectory.appending(path: "Arc Data Export.md")
        previews = []
        duringPreview = nil
        ArcImportController.chooseFileOverride = { [unowned self] in exportFile }
        ArcImportController.previewHandler = { [unowned self] preview in
            previews.append(preview)
            duringPreview?()
            return true
        }
    }

    override func tearDown() async throws {
        ArcImportController.chooseFileOverride = nil
        ArcImportController.previewHandler = nil
        try await super.tearDown()
    }

    func link(_ name: String) -> String { server.url("/page/\(name)").absoluteString }

    func importExport(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        try Data(text.utf8).write(to: exportFile)
        try performMenu("File", "Import Arc Export File…", file: file, line: line)
    }

    /// A space's kept tree, depth first, as "depth|kind|title|address".
    func outline(of space: SpaceID, parent: NodeID? = nil) -> [String] {
        var lines: [String] = []
        func walk(_ parent: NodeID?, _ depth: Int) {
            for node in state.children(of: .kept(space), parent: parent) {
                lines.append("\(depth)|\(node.kind.rawValue)|\(node.title)|\(node.url?.absoluteString ?? "")")
                if node.kind == .folder { walk(node.id, depth + 1) }
            }
        }
        walk(parent, 0)
        return lines
    }

    func node(titled title: String, in space: SpaceID? = nil) throws -> Node {
        try XCTUnwrap(state.nodes.values.first { $0.title == title && (space == nil || $0.container.spaceID == space) }, title)
    }

    /// The nodes added since `before`, counted by kind.
    func added(since before: BrowserState) -> (links: Int, folders: Int, ids: Set<NodeID>) {
        let ids = Set(state.nodes.keys).subtracting(before.nodes.keys)
        let kinds = ids.compactMap { state.nodes[$0]?.kind }
        return (kinds.filter { $0 == .tab }.count, kinds.filter { $0 == .folder }.count, ids)
    }

    /// No imported row has a page: nothing was loaded or requested for it.
    func assertNothingLoaded(_ ids: Set<NodeID>, file: StaticString = #filePath, line: UInt = #line) {
        for id in ids { XCTAssertNil(browser.liveTabs[id], "\(state.nodes[id]?.title ?? "?") has no page", file: file, line: line) }
    }

    func liveFormTab() async throws -> (tab: BrowserTab, token: String, webView: WKWebView) {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/form").absoluteString)
        try await waitForLoad(tab, title: "Form")
        try await js("document.getElementById('field').value = 'still here'", in: tab)
        let raw = try await js("return window.__token", in: tab)
        let token = try XCTUnwrap(raw as? String)
        return (tab, token, try XCTUnwrap(tab.webView))
    }

    func assertSamePage(_ tab: BrowserTab, token: String, webView: WKWebView,
                        file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertTrue(browser.liveTabs[tab.nodeID] === tab, "same live tab", file: file, line: line)
        XCTAssertTrue(tab.webView === webView, "same web view", file: file, line: line)
        let value = try await js("return document.getElementById('field').value", in: tab) as? String
        XCTAssertEqual(value, "still here", "typed input survived", file: file, line: line)
        let now = try await js("return window.__token", in: tab) as? String
        XCTAssertEqual(now, token, "same JS heap", file: file, line: line)
        XCTAssertEqual(server.count("/form"), 1, "no second request", file: file, line: line)
        XCTAssertEqual(tab.committedNavigationCount, 1, "no reload", file: file, line: line)
    }

    // MARK: Journeys

    /// The first import lands in a library that is in use: a page with typed input, the person's own
    /// "Reading" folder, a favorite and a second space. The export mixes scripts and emoji, a decomposed
    /// accent, repeated headings and addresses, deep nesting, an empty heading, a password in an address
    /// and one line of every kind Loon skips.
    func testAMigrationIntoALibraryInUseAddsOnlyTheArcSpaceAndOpensNothing() async throws {
        let home = window.spaceID
        let (tab, token, webView) = try await liveFormTab()
        let mine = NodeID(), kept = NodeID(), favorite = NodeID()
        browser.perform([.createFolder(id: mine, title: "Reading", at: Location(.kept(home))),
                         .openTab(id: kept, url: server.url("/page/mine"), title: "Mine", at: Location(.kept(home), parent: mine)),
                         .openTab(id: favorite, url: server.url("/page/fav"), title: "Fav", at: Location(.favorites(window.profileID)))],
                        in: window)
        let work = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Work"))
        browser.perform([.openTab(id: NodeID(), url: server.url("/page/work"), title: "Work page", at: Location(.temporary(work)))], in: window)
        window.show(space: home)
        XCTAssertTrue(window.selectedTab === tab)
        let decomposed = "Cafe\u{301}"
        let secret = server.url("/page/secret").absoluteString.replacingOccurrences(of: "http://", with: "http://reader:hunter2@")
        let export = """
            - \(link("loose"))
            # Reading
            - [Ünïcödé ☕ 日本語](\(link("unicode")))
            - [مرحبا بالعالم](\(link("rtl")))
            - \(link("dup"))
            - <\(link("dup"))>
            ## 🌊 Deep
            ### Deeper
            #### Deepest
            - [Bottom](\(link("bottom")))
            # Reading
            - [Second reading](\(link("second")))
            #
            - [Under untitled](\(link("untitled")))
            # \(decomposed)
            Some prose that is not a link.
            - two links \(link("x")) \(link("y"))
            - mailto:someone@example.test
            - [Broken](https://)
            - [Accent](\(link("accent")))
            - [Secret](\(secret))
            - [Truncated](\(link("trunc"))
            """
        let before = state
        let requests = server.requests.count

        try importExport(export)

        let preview = try XCTUnwrap(previews.first)
        XCTAssertEqual(preview.title, "Import 10 links and 7 folders from Arc?")
        XCTAssertTrue(preview.message.contains("1 address includes a user name or password, which Loon leaves out."), preview.message)
        XCTAssertTrue(preview.message.contains("1 heading has no name and becomes a folder named “Untitled”."), preview.message)
        XCTAssertTrue(preview.message.contains("Skipped 5 lines that aren’t web links: line 16 (text), line 17 (not a link), "
                                               + "line 18 (mailto: link), line 19 (incomplete address"), preview.message)
        XCTAssertTrue(preview.message.contains("line 22 (not a link)."), preview.message)
        let arc = window.spaceID
        XCTAssertNotEqual(arc, home)
        XCTAssertEqual(state.spaces[arc]?.name, "Arc")
        XCTAssertEqual(outline(of: arc), [
            "0|tab||\(link("loose"))",
            "0|folder|Reading|",
            "1|tab|Ünïcödé ☕ 日本語|\(link("unicode"))",
            "1|tab|مرحبا بالعالم|\(link("rtl"))",
            "1|tab||\(link("dup"))",
            "1|tab||\(link("dup"))",
            "1|folder|🌊 Deep|",
            "2|folder|Deeper|",
            "3|folder|Deepest|",
            "4|tab|Bottom|\(link("bottom"))",
            "0|folder|Reading|",
            "1|tab|Second reading|\(link("second"))",
            "0|folder|Untitled|",
            "1|tab|Under untitled|\(link("untitled"))",
            "0|folder|\(decomposed)|",
            "1|tab|Accent|\(link("accent"))",
            "1|tab|Secret|\(link("secret"))",
        ])
        XCTAssertEqual(Array(try node(titled: decomposed, in: arc).title.utf8), Array(decomposed.utf8), "the title is kept byte for byte")
        let delta = added(since: before)
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: delta.links, folders: delta.folders))
        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Imported \(delta.links) links and \(delta.folders) folders from Arc into “Arc”. Skipped 5 lines that aren’t web links.")
        assertNothingLoaded(delta.ids)
        XCTAssertEqual(server.requests.count, requests, "the import requested nothing")

        // Everything that was there is as it was, the person's own "Reading" folder included.
        for (id, old) in before.nodes { XCTAssertEqual(state.nodes[id], old, old.title) }
        XCTAssertEqual(state.archive, before.archive)
        for (id, old) in before.spaces { XCTAssertEqual(state.spaces[id], old) }
        XCTAssertEqual(state.children(ofFolder: mine).map(\.id), [kept])
        XCTAssertNil(browser.liveTabs[kept])

        // The password never reached the library or anything else Loon saved.
        let files = FileManager.default.enumerator(at: dataDirectory, includingPropertiesForKeys: [.isRegularFileKey])!
            .compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .filter { $0.lastPathComponent != exportFile.lastPathComponent }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let data = try Data(contentsOf: file)
            XCTAssertNil(data.range(of: Data("hunter2".utf8)), "no password in \(file.lastPathComponent)")
        }

        // Back home, the page with typed input is the same page.
        window.show(space: home)
        XCTAssertTrue(window.selectedTab === tab)
        try await assertSamePage(tab, token: token, webView: webView)
        XCTAssertEqual(server.requests.count, requests)

        // A relaunch restores the import as it was.
        let saved = outline(of: arc)
        try relaunch()
        XCTAssertEqual(outline(of: arc), saved)
        XCTAssertEqual(state.spaces[arc]?.name, "Arc")
    }

    /// After the first import the person settles in: renames the space and a folder, moves a folder to a
    /// new space, deletes a tab and a folder, opens and closes a page, unkeeps and closes another. A newer
    /// export adds only what is new, where those folders now are, and says so; one that adds only to the
    /// moved folder shows the space it went to.
    func testSettlingInThenImportingNewerExportsAddsWhatIsNewWhereItNowLives() async throws {
        let v1 = """
            # Personal
            - [One](\(link("one")))
            - [Two](\(link("two")))
            ## Reading
            - [Three](\(link("three")))
            # Work
            - [Four](\(link("four")))
            # Empty

            """
        try importExport(v1)
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: 4, folders: 4))
        let arc = window.spaceID
        let personal = try node(titled: "Personal"), reading = try node(titled: "Reading"), workFolder = try node(titled: "Work")
        let one = try node(titled: "One"), two = try node(titled: "Two"), four = try node(titled: "Four")

        browser.perform([.renameSpace(arc, name: "From Arc"), .renameFolder(personal.id, title: "Me")], in: window)
        let study = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Study"))
        window.show(space: arc)
        XCTAssertTrue(window.moveNodes([reading.id], to: Location(.kept(study)), takeSelection: false))
        XCTAssertEqual(window.sidebar.noticeView.text, "“Reading” moved to Study.")
        browser.perform([.deleteNode(two.id, discardKeptItems: true),
                         .deleteNode(try node(titled: "Empty").id, discardKeptItems: true)], in: window)
        window.select(node: one.id)
        let page = try XCTUnwrap(browser.liveTabs[one.id])
        try await waitForLoad(page, title: "Page one")
        window.closeNode(one.id)
        XCTAssertNil(browser.liveTabs[one.id]?.webView)
        browser.perform([.unkeepTab(four.id)], in: window)
        browser.perform([.closeTab(four.id)], in: window)
        XCTAssertNotNil(state.archive[four.id])
        let requests = server.requests.count
        XCTAssertEqual(server.count("/page/one"), 1)

        // Arc now lists Two again, One under a new title, and two new links.
        let v2 = """
            # Personal
            - [Two](\(link("two")))
            - [One, renamed in Arc](\(link("one")))
            - [Five](\(link("five")))
            ## Reading
            - [Three](\(link("three")))
            - [Six](\(link("six")))
            # Work
            - [Four](\(link("four")))
            # Empty

            """
        var before = state
        try importExport(v2)
        XCTAssertEqual(previews.last?.title, "Import 3 links and 1 folder more from Arc?")
        var delta = added(since: before)
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: delta.links, folders: delta.folders))
        XCTAssertEqual(delta.links, 3)
        XCTAssertEqual(delta.folders, 1)
        XCTAssertEqual(outline(of: arc), [
            "0|folder|Me|",
            "1|tab|Page one|\(link("one"))",
            "1|tab|Two|\(link("two"))",
            "1|tab|Five|\(link("five"))",
            "0|folder|Work|",
            "0|folder|Empty|",
        ], "the deleted tab and folder come back at the end, One keeps the title Loon gave it")
        XCTAssertEqual(outline(of: study), [
            "0|folder|Reading|",
            "1|tab|Three|\(link("three"))",
            "1|tab|Six|\(link("six"))",
        ])
        XCTAssertNil(state.nodes[four.id], "the closed tab stays in the archive")
        XCTAssertNotNil(state.archive[four.id])
        XCTAssertEqual(state.children(ofFolder: workFolder.id), [])
        XCTAssertEqual(state.spaces[arc]?.name, "From Arc")
        XCTAssertEqual(window.spaceID, arc, "most of what is new went to “From Arc”")
        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Imported 3 links and 1 folder from Arc into “From Arc” and “Study”. 6 links and folders were already in Loon.")
        assertNothingLoaded(delta.ids)
        XCTAssertEqual(server.requests.count, requests)

        // Arc adds one link, under the folder that now lives in Study.
        before = state
        try importExport(v2.replacingOccurrences(of: "## Reading\n", with: "## Reading\n- [Seven](\(link("seven")))\n"))
        delta = added(since: before)
        XCTAssertEqual(delta.links, 1)
        XCTAssertEqual(outline(of: study).last, "1|tab|Seven|\(link("seven"))")
        XCTAssertEqual(window.spaceID, study, "the window shows where the new link went")
        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Imported 1 link from Arc into “Study”. 10 links and folders were already in Loon.")
        assertNothingLoaded(delta.ids)
        XCTAssertEqual(server.requests.count, requests)

        // The same file again adds nothing.
        before = state
        try performMenu("File", "Import Arc Export File…")
        XCTAssertEqual(ArcImportController.lastOutcome, .nothingToAdd)
        XCTAssertEqual(state, before)
    }

    /// A folder the person moved to another profile receives nothing from a later import, the other
    /// profile is untouched, and the notice says what was left out, as the preview did.
    func testAFolderMovedToAnotherProfileIsLeftOutAndTheNoticeSaysSo() throws {
        try importExport("# Personal\n- [One](\(link("one")))\n# Work\n- [Four](\(link("four")))\n")
        let workFolder = try node(titled: "Work")
        let other = ProfileID(), otherSpace = SpaceID()
        browser.perform([.createProfile(id: other, name: "Other", firstSpaceID: otherSpace)], in: window)
        profileIDs.insert(other.rawValue)
        XCTAssertNotNil(browser.perform([.move([workFolder.id], to: Location(.kept(otherSpace)), crossProfile: .confirmed)], in: window))
        let otherBefore = state.nodes.values.filter { state.profileID(ofNode: $0.id) == other }

        let before = state
        try importExport("""
            # Personal
            - [One](\(link("one")))
            - [Two](\(link("two")))
            # Work
            - [Four](\(link("four")))
            - [Five](\(link("five")))

            """)
        // Four is still in Loon, in the other profile; Five has nowhere to go in this one.
        XCTAssertTrue(previews.last?.message.contains("1 item is left out because its folder is now in another profile.") == true,
                      previews.last?.message ?? "")
        let delta = added(since: before)
        XCTAssertEqual(delta.links, 1)
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: 1, folders: 0))
        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Imported 1 link from Arc into “Arc”. 4 links and folders were already in Loon. "
                       + "1 item was left out because its folder is now in another profile.")
        let otherAfter = state.nodes.values.filter { state.profileID(ofNode: $0.id) == other }
        XCTAssertEqual(Set(otherAfter), Set(otherBefore), "nothing was written to the other profile")
    }

    /// The library can change while the preview is open; the import is planned again before it is
    /// written, and the notice reports what was written, not what the preview said.
    func testChangesWhileThePreviewIsOpenAreCountedAsTheyHappen() throws {
        try importExport("# Personal\n- [One](\(link("one")))\n## Reading\n- [Three](\(link("three")))\n")
        let reading = try node(titled: "Reading")
        var atImport: BrowserState?
        duringPreview = { [unowned self] in
            browser.perform([.deleteNode(reading.id, discardKeptItems: true)], in: window)
            atImport = state
        }
        try importExport("# Personal\n- [One](\(link("one")))\n## Reading\n- [Three](\(link("three")))\n- [Six](\(link("six")))\n")
        XCTAssertEqual(previews.last?.title, "Import 1 link more from Arc?")
        let delta = added(since: try XCTUnwrap(atImport))
        XCTAssertEqual(delta.links, 2, "Three came back with its folder, and Six is new")
        XCTAssertEqual(delta.folders, 1)
        XCTAssertNotNil(state.nodes[reading.id], "the folder came back with its old ID")
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: 2, folders: 1))
        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Imported 2 links and 1 folder from Arc into “Arc”. 2 links and folders were already in Loon.")
    }

    /// Refused, unreadable and empty files between good imports leave nothing behind: the library ends
    /// exactly as one good import left it.
    func testRefusedFilesBetweenGoodImportsLeaveNoTrace() throws {
        let good = "# Personal\n- [One](\(link("one")))\n- \(link("two"))\n"
        try importExport("| a | b |\n")
        guard case .refused = ArcImportController.lastOutcome else { return XCTFail("a table is refused") }
        try importExport(good)
        XCTAssertEqual(ArcImportController.lastOutcome, .imported(links: 2, folders: 1))
        let afterGood = state
        let hostile: [Data] = [
            Data("# A\n- \(link("x"))\n- \(link("y"))\0\n".utf8),
            Data("# Personal\n- [Café](\(link("cafe")))".utf8).dropLast(12) + Data([0xC3]),
            Data("---\ntitle: x\n---\n- \(link("z"))\n".utf8),
            Data("# Personal\n```\n- \(link("w"))\n```\n".utf8),
            Data(repeating: 0x0A, count: ArcImport.maximumFileSize + 1),
        ]
        for data in hostile {
            try data.write(to: exportFile)
            try performMenu("File", "Import Arc Export File…")
            guard case .refused = ArcImportController.lastOutcome else {
                return XCTFail("refused, not \(String(describing: ArcImportController.lastOutcome))")
            }
            XCTAssertEqual(state, afterGood)
        }
        try importExport("# Personal\n- javascript:void(0)\n")
        XCTAssertEqual(ArcImportController.lastOutcome, .nothingToAdd)
        try importExport(good)
        XCTAssertEqual(ArcImportController.lastOutcome, .nothingToAdd)
        XCTAssertEqual(state, afterGood)
        XCTAssertEqual(previews.count, 1, "only the good file asked")
    }

    /// An import cannot be taken back as a whole: its folders may be moved to other spaces and its space may
    /// hold the person's own items or an earlier import's. So no preview, first or later, promises that deleting
    /// the Arc space undoes it; each says there is no automatic undo and what deleting a space does.
    func testThePreviewPromisesNoUndoAndSaysWhatDeletingASpaceRemoves() throws {
        let honest = "There’s no automatic undo: to remove what Loon adds, delete the imported folders and tabs where they are. "
            + "Deleting a space deletes everything in it."
        try importExport("# Personal\n- [One](\(link("one")))\n## Reading\n- [Three](\(link("three")))\n")
        let reading = try node(titled: "Reading")
        let study = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Study"))
        XCTAssertTrue(window.moveNodes([reading.id], to: Location(.kept(study)), takeSelection: false))
        try importExport("# Personal\n- [One](\(link("one")))\n- [Two](\(link("two")))\n## Reading\n- [Six](\(link("six")))\n")
        XCTAssertEqual(previews.count, 2)
        for preview in previews {
            XCTAssertTrue(preview.message.contains(honest), preview.message)
            XCTAssertFalse(preview.message.localizedCaseInsensitiveContains("to undo"), preview.message)
        }
    }

    /// A large import is one change that holds Loon for a few seconds before it responds again, so from
    /// `slowImportItems` new folders and tabs the preview says so; below that it does not.
    func testALargeImportSaysInThePreviewThatItTakesAFewSeconds() throws {
        let sentence = "Adding this many can take a few seconds, and Loon won’t respond until it’s done."
        ArcImportController.previewHandler = { [unowned self] preview in
            previews.append(preview)
            return false
        }
        func export(links: Int) -> String {
            (0..<50).map { f in "# Folder \(f)\n" + (0..<links / 50 + (f < links % 50 ? 1 : 0)).map { "- https://example.test/\(f)/\($0)\n" }.joined() }.joined()
        }
        let before = state
        try importExport(export(links: ArcImport.maximumLinks - 1))
        try importExport(export(links: ArcImportController.slowImportItems - 50))
        try importExport(export(links: ArcImportController.slowImportItems - 51))
        try importExport(export(links: 72))
        XCTAssertEqual(previews.map(\.title), ["Import 9,999 links and 50 folders from Arc?", "Import 4,950 links and 50 folders from Arc?",
                                               "Import 4,949 links and 50 folders from Arc?", "Import 72 links and 50 folders from Arc?"])
        XCTAssertEqual(previews.map { $0.message.contains(sentence) }, [true, true, false, false])
        XCTAssertEqual(state, before, "cancelled, nothing written")
    }

    /// The command bar finds an imported tab four folders deep and opens it in the Arc space, loading only
    /// that page.
    func testTheCommandBarFindsAndOpensAnImportedTabDeepInTheOutline() async throws {
        try importExport("""
            # Personal
            ## Deep
            ### Deeper
            #### Deepest
            - [Needle in the outline](\(link("needle")))
            - [Hay](\(link("hay")))

            """)
        let arc = window.spaceID
        let needle = try node(titled: "Needle in the outline")
        for folder in ["Personal", "Deep", "Deeper", "Deepest"] {
            browser.perform([.setFolderExpanded(try node(titled: folder).id, false)], in: window)
        }
        let home = try XCTUnwrap(state.spaces(in: window.profileID).first { $0.id != arc }).id
        window.show(space: home)
        let requests = server.requests.count

        try performMenu("File", "Search Tabs and Spaces…")
        let bar = try XCTUnwrap(window.commandBar)
        bar.setQuery("needle")
        XCTAssertEqual(bar.results.map(\.title), ["Needle in the outline"])
        // A tab of another space never takes the top row, so Return would search the words: ↓ chooses the tab.
        bar.moveSelection(by: 1)
        XCTAssertEqual(bar.selectedEntry?.title, "Needle in the outline")
        bar.activateSelection()
        XCTAssertEqual(window.spaceID, arc)
        XCTAssertEqual(window.selectedNodeID, needle.id)
        let tab = try XCTUnwrap(browser.liveTabs[needle.id])
        try await waitForLoad(tab, title: "Page needle")
        XCTAssertGreaterThanOrEqual(window.sidebar.row(of: needle.id), 0, "its folders opened to show it")
        XCTAssertEqual(server.requests.count, requests + 1)
        XCTAssertEqual(server.count("/page/hay"), 0)
    }
}
