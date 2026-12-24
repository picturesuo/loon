// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// Arc's export (`Arc Data Export.md`) has no published layout, so these fixtures are synthetic,
/// written from Arc's description: a section per Space listing Favorites, pinned tabs and folders
/// as links. They exercise the generic outline reader, not any one Arc build.
@MainActor
@Suite struct ArcImportTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    /// Headings at several levels, a repeated heading, titled, bare and angle links, a duplicate
    /// link, Unicode, an internationalized host, parentheses and escapes, a user name and password,
    /// list markers of every kind and a link before the first heading.
    static let fixture = """
        - https://loose.example.test/first
        # Personal
        ## Favorites
        - https://mail.example.test/inbox
        - [Calendar, week view](https://calendar.example.test/week?view=7&tz=Europe%2FBerlin)
        ## Reading ##
        - <https://news.example.test/a>
        - https://news.example.test/a
        ### Deep
        #### Deeper
          - [Café ☕ 日本語 notes](https://例え.jp/パス?q=日本#frag)
          - [Paren](https://en.wikipedia.org/wiki/Foo_(bar))
          - [Escaped \\] bracket](https://example.test/x\\_y "a tooltip")
        ## Reading
        + https://news.example.test/a
        # Work
        * https://user:secret@intranet.example.test/wiki
        1. HTTPS://Example.TEST/Numbered
        2) http://example.test:8080/port

        """

    /// What `fixture` must become, depth first: depth, folder name or tab title, and for a tab the
    /// address exactly as written in the file.
    static let expected: [(depth: Int, title: String, address: String?)] = [
        (0, "", "https://loose.example.test/first"),
        (0, "Personal", nil),
        (1, "Favorites", nil),
        (2, "", "https://mail.example.test/inbox"),
        (2, "Calendar, week view", "https://calendar.example.test/week?view=7&tz=Europe%2FBerlin"),
        (1, "Reading", nil),
        (2, "", "https://news.example.test/a"),
        (2, "", "https://news.example.test/a"),
        (2, "Deep", nil),
        (3, "Deeper", nil),
        (4, "Café ☕ 日本語 notes", "https://例え.jp/パス?q=日本#frag"),
        (4, "Paren", "https://en.wikipedia.org/wiki/Foo_(bar)"),
        (4, "Escaped ] bracket", "https://example.test/x_y"),
        (1, "Reading", nil),
        (2, "", "https://news.example.test/a"),
        (0, "Work", nil),
        (1, "", "https://user:secret@intranet.example.test/wiki"),
        (1, "", "HTTPS://Example.TEST/Numbered"),
        (1, "", "http://example.test:8080/port"),
    ]

    // MARK: Helpers

    func parse(_ text: String) throws(ArcImport.Rejection) -> ArcImport.Export {
        try ArcImport.parse(Data(text.utf8))
    }

    @discardableResult
    func importText(_ text: String, into store: LoonStore, profile: ProfileID? = nil) throws -> ArcImport.Plan {
        let plan = try ArcImport.plan(parse(text), into: profile ?? store.profile, state: store.state)
        if !plan.isEmpty { try store.perform(plan.commands) }
        return plan
    }

    /// Checks the kept tree of `space` against `expected`, field by field: folder names, tab titles
    /// byte for byte, each tab's URL and home URL equal to the source address as `URL(string:)`
    /// parses it with any user name and password removed, and the order of every level.
    func expectOutline(_ state: BrowserState, space: SpaceID, _ expected: [(depth: Int, title: String, address: String?)],
                       sourceLocation: SourceLocation = #_sourceLocation) {
        var actual: [(depth: Int, node: Node)] = []
        func walk(_ parent: NodeID?, _ depth: Int) {
            for node in state.children(of: .kept(space), parent: parent) {
                actual.append((depth, node))
                if node.kind == .folder { walk(node.id, depth + 1) }
            }
        }
        walk(nil, 0)
        #expect(actual.count == expected.count, "node count", sourceLocation: sourceLocation)
        for (got, want) in zip(actual, expected) {
            #expect(got.depth == want.depth, "depth of \(want.title)", sourceLocation: sourceLocation)
            #expect(Array(got.node.title.utf8) == Array(want.title.utf8), "title \(want.title)", sourceLocation: sourceLocation)
            #expect(got.node.customTitle == nil, sourceLocation: sourceLocation)
            if let address = want.address {
                let source = URL(string: address)!.removingUserInfo.absoluteString
                #expect(got.node.kind == .tab, sourceLocation: sourceLocation)
                #expect(got.node.url?.absoluteString == source, "url of \(address)", sourceLocation: sourceLocation)
                #expect(got.node.homeURL?.absoluteString == source, "home url of \(address)", sourceLocation: sourceLocation)
            } else {
                #expect(got.node.kind == .folder, "\(want.title) is a folder", sourceLocation: sourceLocation)
            }
        }
    }

    /// A store holding a folder, a kept tab, a temporary tab, a favorite, a second space and an
    /// archived tab, none of which an import may touch.
    func seededStore() throws -> LoonStore {
        let store = try LoonStore(url: dir.database)
        let folder = try store.folder("Mine")
        try store.openTab("kept", in: .kept(store.space), parent: folder)
        try store.openTab("temp")
        try store.openTab("favorite", in: .favorites(store.profile))
        let closed = try store.openTab("closed")
        try store.perform(.closeTab(closed))
        try store.perform(.createSpace(profileID: store.profile, name: "Second"))
        return store
    }

    // MARK: Fidelity

    @Test func theOutlineBecomesOneSpaceOfNestedFoldersAndKeptTabsInFileOrder() throws {
        let store = try LoonStore(url: dir.database)
        let plan = try importText(Self.fixture, into: store)
        #expect(plan.createsSpace)
        #expect(plan.linksToAdd == 12)
        #expect(plan.foldersToAdd == 7)
        #expect(plan.alreadyImported == 0)
        #expect(plan.removedUserInfo == 1)
        let space = try #require(store.state.spaces[plan.spaceID])
        #expect(space.name == "Arc")
        #expect(space.profileID == store.profile)
        expectOutline(store.state, space: plan.spaceID, Self.expected)
        #expect(!store.state.nodes.values.contains { $0.url?.absoluteString.contains("secret") == true })
        store.close()
    }

    @Test func lineEndingsByteOrderMarkAndAMissingFinalNewlineReadTheSame() throws {
        let plain = try parse(Self.fixture)
        let crlf = try parse("\u{FEFF}" + Self.fixture.replacingOccurrences(of: "\n", with: "\r\n"))
        let cr = try parse(Self.fixture.replacingOccurrences(of: "\n", with: "\r"))
        let unterminated = try parse(String(Self.fixture.dropLast()))
        #expect(crlf == plain)
        #expect(cr == plain)
        #expect(unterminated == plain)
    }

    @Test func headingsWithoutTextBecomeUntitledFolders() throws {
        let export = try parse("#\n- https://a.example.test/\n## ##\n- https://b.example.test/\n### C#\n- https://c.example.test/\n")
        #expect(export.untitledFolderCount == 2)
        let store = try LoonStore(url: dir.database)
        let plan = try importText("#\n- https://a.example.test/\n## ##\n- https://b.example.test/\n### C#\n- https://c.example.test/\n", into: store)
        expectOutline(store.state, space: plan.spaceID, [
            (0, "Untitled", nil), (1, "", "https://a.example.test/"),
            (1, "Untitled", nil), (2, "", "https://b.example.test/"),
            (2, "C#", nil), (3, "", "https://c.example.test/"),
        ])
        store.close()
    }

    @Test func aHeadingThatSkipsLevelsNestsUnderTheNearestShallowerOne() throws {
        let store = try LoonStore(url: dir.database)
        let plan = try importText("## First\n- https://a.example.test/\n# Top\n#### Four\n- https://b.example.test/\n## Two\n", into: store)
        expectOutline(store.state, space: plan.spaceID, [
            (0, "First", nil), (1, "", "https://a.example.test/"),
            (0, "Top", nil), (1, "Four", nil), (2, "", "https://b.example.test/"),
            (1, "Two", nil),
        ])
        store.close()
    }

    // MARK: Empty and unsupported input

    @Test func aFileWithoutLinksImportsNothing() throws {
        let store = try LoonStore(url: dir.database)
        let before = store.state
        for text in ["", "\n\n", "\u{FEFF}", "# Only\n## Headings\n", "Some words.\n- not a link\n"] {
            let export = try parse(text)
            #expect(export.linkCount == 0)
            let plan = try ArcImport.plan(export, into: store.profile, state: store.state)
            #expect(plan.isEmpty, "\(text.debugDescription) plans nothing")
            #expect(plan.linksToAdd == 0 && plan.foldersToAdd == 0)
        }
        #expect(store.state == before)
        store.close()
    }

    @Test func linesThatAreNotWebLinksAreSkippedWithTheirLineAndReason() throws {
        let text = """
            Exported from Arc
            # Space
            - just some words
            - javascript:alert(1)
            - mailto:someone@example.test
            - file:///etc/hosts
            - data:text/html,hi
            - about:blank
            - arc://settings
            - chrome-extension://abc/page.html
            - example.com/no-scheme
            - [relative](docs/page)
            - https://exa mple.test
            - https:nohost
            - [broken](https://example.test/x
            - https://ok.example.test/
            #hashtag line
            ####### seven
            -
            <https://not-in-a-list.example.test/>
            A sentence with https://in-a-sentence.example.test/ inside.
            mailto:not-in-a-list@example.test
            [Titled, not in a list](https://titled.example.test/)
            ---
            """
        let export = try parse(text)
        typealias R = ArcImport.SkippedLine.Reason
        let expected: [(Int, R)] = [
            (1, .text), (3, .notALink), (4, .unsupportedScheme("javascript")), (5, .unsupportedScheme("mailto")),
            (6, .unsupportedScheme("file")), (7, .unsupportedScheme("data")), (8, .unsupportedScheme("about")),
            (9, .unsupportedScheme("arc")), (10, .unsupportedScheme("chrome-extension")), (11, .notALink),
            (12, .invalidAddress), (13, .notALink), (14, .invalidAddress), (15, .notALink),
            (17, .text), (18, .text), (19, .notALink), (21, .text), (22, .unsupportedScheme("mailto")), (24, .text),
        ]
        #expect(export.skipped.map(\.line) == expected.map(\.0))
        #expect(export.skipped.map(\.reason) == expected.map(\.1))
        #expect(export.skipped.first?.excerpt == "Exported from Arc")
        #expect(export.linkCount == 3)

        let store = try LoonStore(url: dir.database)
        let plan = try importText(text, into: store)
        expectOutline(store.state, space: plan.spaceID, [
            (0, "Space", nil), (1, "", "https://ok.example.test/"), (1, "", "https://not-in-a-list.example.test/"),
            (1, "Titled, not in a list", "https://titled.example.test/"),
        ])
        store.close()
    }

    @Test func longSkippedLinesAreShortenedInTheirExcerpt() throws {
        let export = try parse("- " + String(repeating: "word ", count: 40))
        let excerpt = try #require(export.skipped.first?.excerpt)
        #expect(excerpt.count == 80)
        #expect(excerpt.hasSuffix("…"))
    }

    // MARK: Refused files

    @Test func filesThatAreNotAListOfLinksAreRefusedWhole() throws {
        let store = try seededStore()
        let state = store.state
        let dump = try logicalDump(dir.database)
        let link = "- https://example.test/ok\n"
        let cases: [(Data, ArcImport.Rejection)] = [
            (Data([0x23, 0x20, 0x41, 0x0A, 0x2D, 0x20, 0xC3]), .notUTF8),
            (Data([0xFF, 0xFE, 0x23, 0x00]), .notText),
            (Data((link + "- https://example.test/\0\n").utf8), .notText),
            (Data(repeating: 0x20, count: ArcImport.maximumFileSize + 1), .tooLarge),
            (Data((link + "- https://example.test/" + String(repeating: "a", count: ArcImport.maximumLineLength)).utf8), .lineTooLong(line: 2)),
            (Data((0...ArcImport.maximumLinks).map { "- https://example.test/\($0)\n" }.joined().utf8), .tooManyLinks),
            (Data("---\ntitle: Arc\n---\n\(link)".utf8), .frontMatter),
            (Data("# A\n\(link)```\n\(link)```\n".utf8), .codeBlock(line: 3)),
            (Data("# A\n~~~\n".utf8), .codeBlock(line: 2)),
            (Data("\(link)| a | b |\n".utf8), .table(line: 2)),
            (Data("a | b\n--- | :---:\n".utf8), .table(line: 2)),
            (Data("\(link)<div>\n".utf8), .html(line: 2)),
            (Data("<!-- exported -->\n\(link)".utf8), .html(line: 1)),
            (Data("</p>\n".utf8), .html(line: 1)),
            (Data((link + String(repeating: " ", count: ArcImport.maximumIndent + 1) + "- https://example.test/deep\n").utf8),
             .nestedTooDeeply(line: 2)),
            (Data((link + String(repeating: "\t", count: 9) + "- https://example.test/deep\n").utf8), .nestedTooDeeply(line: 2)),
        ]
        for (data, rejection) in cases {
            #expect(throws: rejection) { try ArcImport.parse(data) }
        }
        // At the limits, files still read.
        #expect(try ArcImport.parse(Data((link + String(repeating: " ", count: ArcImport.maximumIndent) + "- https://example.test/deep\n").utf8)).linkCount == 2)
        #expect(try ArcImport.parse(Data((1...ArcImport.maximumLinks).map { "- https://example.test/\($0)\n" }.joined().utf8)).linkCount == ArcImport.maximumLinks)
        #expect(try ArcImport.parse(Data("- https://example.test/\(String(repeating: "a", count: ArcImport.maximumLineLength - 25))".utf8)).linkCount == 1)
        // Nothing was written.
        #expect(store.state == state)
        store.close()
        #expect(try logicalDump(dir.database) == dump)
    }

    // MARK: Repeat imports

    @Test func importingTheSameFileAgainAddsNothing() throws {
        let store = try LoonStore(url: dir.database)
        let first = try importText(Self.fixture, into: store)
        let after = store.state
        let again = try ArcImport.plan(parse(Self.fixture), into: store.profile, state: store.state)
        #expect(again.isEmpty)
        #expect(!again.createsSpace)
        #expect(again.spaceID == first.spaceID)
        #expect(again.alreadyImported == first.linksToAdd + first.foldersToAdd)
        #expect(again.linksToAdd == 0 && again.foldersToAdd == 0)
        #expect(store.state == after)
        store.close()
    }

    @Test func aNewerExportAddsOnlyWhatIsNewAndRespectsTheLibrarysChanges() throws {
        let store = try LoonStore(url: dir.database)
        let first = try importText(Self.fixture, into: store)
        let space = first.spaceID
        func node(_ title: String, _ parentTitle: String? = nil) throws -> Node {
            try #require(store.state.nodes.values.first {
                ($0.title == title || $0.url?.absoluteString == title)
                    && (parentTitle == nil || $0.parentID.flatMap { store.state.nodes[$0]?.title } == parentTitle)
            })
        }
        // Delete one tab, archive another, rename the space and a folder, and move a folder to another space.
        let deleted = try node("https://mail.example.test/inbox")
        try store.perform(.deleteNode(deleted.id, discardKeptItems: true))
        let archived = try node("https://loose.example.test/first")
        try store.perform([.unkeepTab(archived.id), .closeTab(archived.id)])
        #expect(store.state.archive[archived.id] != nil)
        try store.perform(.renameSpace(space, name: "From Arc"))
        let work = try node("Work")
        try store.perform(.renameFolder(work.id, title: "Job"))
        let other = SpaceID()
        try store.perform([.createSpace(id: other, profileID: store.profile, name: "Other"), .move([work.id], to: Location(.kept(other)))])

        let newer = Self.fixture + "- https://example.test/added-later\n"
        let plan = try importText(newer, into: store)
        #expect(!plan.createsSpace)
        #expect(plan.linksToAdd == 2, "the deleted tab and the new one")
        #expect(plan.foldersToAdd == 0)
        #expect(plan.alreadyImported == 11 + 7, "every other link, the archived one included, and every folder")
        #expect(store.state.archive[archived.id] != nil, "the archived tab stays archived, not duplicated")
        #expect(store.state.nodes[archived.id] == nil)
        // The deleted tab is back where it was, with its old ID.
        let restored = try #require(store.state.nodes[deleted.id])
        #expect(restored.parentID.flatMap { store.state.nodes[$0]?.title } == "Favorites")
        #expect(restored.position == 1, "appended after what the folder holds")
        // The new link went into the renamed, moved folder, at its end.
        let moved = store.state.children(of: .kept(other), parent: work.id)
        #expect(moved.map { $0.url!.absoluteString } == [
            "https://intranet.example.test/wiki", "HTTPS://Example.TEST/Numbered", "http://example.test:8080/port",
            "https://example.test/added-later",
        ])
        #expect(store.state.spaces[space]?.name == "From Arc")
        store.close()
    }

    @Test func aFolderMovedToAnotherProfileReceivesNothing() throws {
        let store = try LoonStore(url: dir.database)
        let first = try importText(Self.fixture, into: store)
        let otherProfile = ProfileID(), otherSpace = SpaceID()
        try store.perform(.createProfile(id: otherProfile, name: "Other", firstSpaceID: otherSpace))
        let work = try #require(store.state.nodes.values.first { $0.title == "Work" })
        try store.perform(.move([work.id], to: Location(.kept(otherSpace)), crossProfile: .confirmed))
        let otherBefore = store.state.nodes.values.filter { store.state.profileID(ofNode: $0.id) == otherProfile }

        let plan = try importText(Self.fixture.replacingOccurrences(of: "# Work\n", with: "# Work\n- https://example.test/new\n"),
                                  into: store, profile: first.profileID)
        #expect(plan.inAnotherProfile == 1)
        #expect(plan.linksToAdd == 0)
        let otherAfter = store.state.nodes.values.filter { store.state.profileID(ofNode: $0.id) == otherProfile }
        #expect(Set(otherAfter) == Set(otherBefore), "no write reached the other profile")
        store.close()
    }

    @Test func eachProfileGetsItsOwnImport() throws {
        let store = try LoonStore(url: dir.database)
        let first = try importText(Self.fixture, into: store)
        let otherProfile = ProfileID()
        try store.perform(.createProfile(id: otherProfile, name: "Other"))
        let afterFirst = store.state.nodes
        let second = try importText(Self.fixture, into: store, profile: otherProfile)
        #expect(second.spaceID != first.spaceID)
        #expect(second.linksToAdd == first.linksToAdd)
        #expect(store.state.spaces[second.spaceID]?.profileID == otherProfile)
        for (id, node) in afterFirst { #expect(store.state.nodes[id] == node) }
        expectOutline(store.state, space: second.spaceID, Self.expected)
        store.close()
    }

    @Test func stableIDsDependOnEveryPart() {
        #expect(ArcImport.stableID(["a", "b"]) == ArcImport.stableID(["a", "b"]))
        #expect(ArcImport.stableID(["ab"]) != ArcImport.stableID(["a", "b"]))
        #expect(ArcImport.stableID(["a", "bc"]) != ArcImport.stableID(["ab", "c"]))
        let id = ArcImport.stableID(["x"]).uuid
        #expect(id.6 >> 4 == 8, "version 8")
        #expect(id.8 >> 6 == 2, "RFC 9562 variant")
    }

    /// A repeated import finds what an earlier one added by these IDs, so each seed's IDs stay as libraries hold
    /// them (`ArcImport.Source.idSeed`). The expected values were worked out with Python's hashlib, outside Loon.
    @Test func eachImportsIDsStayTheSame() {
        let profile = ProfileID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
        #expect(ArcImport.spaceID(in: profile, source: .arc).rawValue.uuidString == "D83EB695-463E-804A-A024-55A4B2CA5415")
        #expect(ArcImport.spaceID(in: profile, source: .bookmarks).rawValue.uuidString
            == "21DC4520-C0EF-89EC-A948-7936E40C6A2D")
        #expect(ArcSidebarImport.stableID(["space", "E6D3B5F4-1E0A-4C7E-9B39-2A7C3F1D0A11", profile.description]).uuidString
            == "2E878DE0-CBD4-88F2-9FAC-964D61FE986A")
    }

    // MARK: Atomicity, durability and isolation

    @Test func aWriteFailingMidImportLeavesNoTrace() throws {
        let store = try seededStore()
        let before = store.state
        let plan = try ArcImport.plan(parse(Self.fixture), into: store.profile, state: store.state)
        var writes = 0
        store.afterEachWrite = {
            writes += 1
            return writes == 10 ? .database(code: SQLITE_FULL, message: "disk full (simulated)") : nil
        }
        expectError(.database(code: SQLITE_FULL, message: "disk full (simulated)")) { () throws(CoreError) in
            try store.perform(plan.commands)
        }
        #expect(writes == 10)
        #expect(store.state == before)
        store.afterEachWrite = nil
        store.close()
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.state == before)
        #expect(reopened.state.spaces[plan.spaceID] == nil)
        // And the same plan still applies in full afterwards.
        try reopened.perform(plan.commands)
        expectOutline(reopened.state, space: plan.spaceID, Self.expected)
        reopened.close()
    }

    @Test func theImportSurvivesReopeningTheLibrary() throws {
        let store = try LoonStore(url: dir.database)
        let plan = try importText(Self.fixture, into: store)
        let saved = store.state
        store.close()
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.state == saved)
        expectOutline(reopened.state, space: plan.spaceID, Self.expected)
        reopened.close()
    }

    @Test func everythingOutsideTheImportSpaceIsUnchanged() throws {
        let store = try seededStore()
        let before = store.state
        let plan = try importText(Self.fixture, into: store)
        let after = store.state
        #expect(after.profiles == before.profiles)
        #expect(after.selectedSpaceID == before.selectedSpaceID)
        #expect(after.archive == before.archive)
        for (id, space) in before.spaces { #expect(after.spaces[id] == space) }
        #expect(Set(after.spaces.keys).subtracting(before.spaces.keys) == [plan.spaceID])
        for (id, node) in before.nodes { #expect(after.nodes[id] == node) }
        for id in Set(after.nodes.keys).subtracting(before.nodes.keys) {
            #expect(after.nodes[id]?.container == .kept(plan.spaceID))
        }
        #expect(after.spaces[plan.spaceID]?.position == before.spaces(in: store.profile).count, "the new space comes last")
        store.close()
    }

    @Test func theSourceFileIsOnlyRead() throws {
        let source = dir.url.appendingPathComponent("Arc Data Export.md")
        try Data(Self.fixture.utf8).write(to: source)
        let digest = SHA256.hash(data: try Data(contentsOf: source))
        let modified = try FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date
        let store = try LoonStore(url: dir.database)
        let plan = try ArcImport.plan(ArcImport.parse(Data(contentsOf: source)), into: store.profile, state: store.state)
        try store.perform(plan.commands)
        #expect(SHA256.hash(data: try Data(contentsOf: source)) == digest)
        #expect(try FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date == modified)
        store.close()
    }

    // MARK: appendNodes

    @Test func appendNodesMatchesCreatingEachNodeAtTheEnd() throws {
        let store = try seededStore()
        let space = store.space, profile = store.profile
        let existing = try #require(store.state.nodes.values.first { $0.kind == .folder })
        let newFolder = NodeID(), nested = NodeID()
        let nodes = [
            NewNode(.tab(url: page("t1"), title: "T1"), at: Location(.temporary(space))),
            NewNode(.tab(url: URL(string: "https://u:p@example.test/f")!, title: ""), at: Location(.favorites(profile))),
            NewNode(.tab(url: page("k1"), title: " spaced "), at: Location(.kept(space), parent: existing.id)),
            NewNode(id: newFolder, .folder(title: "  New  "), at: Location(.kept(space))),
            NewNode(id: nested, .folder(title: "Nested"), at: Location(.kept(space), parent: newFolder)),
            NewNode(.tab(url: page("k2"), title: "K2"), at: Location(.kept(space), parent: nested)),
            NewNode(.tab(url: page("k3"), title: "K3"), at: Location(.kept(space), parent: newFolder)),
        ]
        // The same IDs both ways, so the two results can be compared whole.
        let oneByOne: [Command] = nodes.map { node in
            switch node.content {
            case let .folder(title): .createFolder(id: node.id, title: title, at: node.location)
            case let .tab(url, title): .openTab(id: node.id, url: url, title: title, at: node.location)
            }
        }
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let (appended, appendedEffects) = try store.state.applying([.appendNodes(nodes)], now: now)
        let (created, createdEffects) = try store.state.applying(oneByOne, now: now)
        #expect(appended == created)
        #expect(appendedEffects == createdEffects)
        #expect(appended.nodes[nodes[1].id]?.url?.absoluteString == "https://example.test/f")
        store.close()
    }

    @Test func appendNodesRefusesWhatCreatingEachNodeWouldAndChangesNothing() throws {
        let store = try seededStore()
        let space = store.space, profile = store.profile
        let kept = try #require(store.state.nodes.values.first { $0.kind == .tab && $0.isKept })
        let archived = try #require(store.state.archive.keys.first)
        let repeated = NodeID()
        let before = store.state
        let cases: [([NewNode], CoreError)] = [
            ([NewNode(.tab(url: page("a"), title: ""), at: Location(.kept(space), index: 0))], .invalidLocation("appended nodes go at the end")),
            ([NewNode(id: kept.id, .tab(url: page("a"), title: ""), at: Location(.kept(space)))], .duplicateID("node \(kept.id)")),
            ([NewNode(id: archived, .tab(url: page("a"), title: ""), at: Location(.kept(space)))], .duplicateID("node \(archived)")),
            ([NewNode(id: repeated, .folder(title: "A"), at: Location(.kept(space))), NewNode(id: repeated, .folder(title: "B"), at: Location(.kept(space)))],
             .duplicateID("node \(repeated)")),
            ([NewNode(.folder(title: "F"), at: Location(.favorites(profile)))], .invalidLocation("favorites hold tabs and apps only")),
            ([NewNode(.folder(title: "F"), at: Location(.temporary(space)))], .invalidLocation("temporary tabs are tabs only")),
            ([NewNode(.folder(title: " \n "), at: Location(.kept(space)))], .invalidName),
            ([NewNode(id: NodeID(), .tab(url: page("a"), title: ""), at: Location(.kept(space), parent: kept.id))], .invalidLocation("parent must be a folder in the destination")),
        ]
        for (nodes, error) in cases {
            expectError(error) { () throws(CoreError) in try store.perform(.appendNodes(nodes)) }
            #expect(store.state == before)
        }
        let missing = NodeID()
        expectError(.notFound("folder \(missing)")) { () throws(CoreError) in
            try store.perform(.appendNodes([NewNode(.tab(url: page("a"), title: ""), at: Location(.kept(space), parent: missing))]))
        }
        #expect(store.state == before)
        store.close()
    }

    // MARK: Size

    /// Imports a file at the link limit and prints how long each step took, for the record; there
    /// is no time limit to pass.
    @Test func aFileAtTheLinkLimitImports() throws {
        var text = ""
        for folder in 0..<100 {
            text += "# Folder \(folder)\n"
            for link in 0..<(ArcImport.maximumLinks / 100) { text += "- [Page \(link)](https://example.test/\(folder)/\(link))\n" }
        }
        let data = Data(text.utf8)
        let store = try LoonStore(url: dir.database)
        let clock = ContinuousClock()
        var export: ArcImport.Export?
        let parse = try clock.measure { export = try ArcImport.parse(data) }
        var plan: ArcImport.Plan?
        let planning = try clock.measure { plan = try ArcImport.plan(export!, into: store.profile, state: store.state) }
        let reduce = try clock.measure { _ = try store.state.applying(plan!.commands, now: Date()) }
        let apply = try clock.measure { try store.perform(plan!.commands) }
        var again: ArcImport.Plan?
        let replan = try clock.measure { again = try ArcImport.plan(export!, into: store.profile, state: store.state) }
        print("ARC-IMPORT-TIMING bytes=\(data.count) links=\(export!.linkCount) folders=\(export!.folderCount) parse=\(parse) plan=\(planning) reduce=\(reduce) perform=\(apply) replan=\(replan)")
        #expect(plan!.linksToAdd == ArcImport.maximumLinks)
        #expect(again!.isEmpty)
        #expect(store.state.nodes.count == ArcImport.maximumLinks + 100)
        store.close()
    }
}
