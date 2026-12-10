// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// Arc imports over time, as a person migrating does them: newer exports that reorder, retitle or
/// re-encode what an earlier one held, files cut short, a failed import tried again, and the bytes the
/// library keeps on disk. Expectations are written out by hand, except `theIDsAnImportGivesArePinned`,
/// which pins the IDs this version produces so a later change to them cannot pass unnoticed: every
/// "already imported" answer depends on them. The exports are synthetic; Arc publishes no exact layout.
@MainActor
@Suite struct ArcImportJourneyTests {
    let dir: TempDirectory

    init() throws { dir = try TempDirectory() }

    @discardableResult
    func importText(_ text: String, into store: LoonStore, profile: ProfileID? = nil) throws -> ArcImport.Plan {
        let plan = try ArcImport.plan(ArcImport.parse(Data(text.utf8)), into: profile ?? store.profile, state: store.state)
        if !plan.isEmpty { try store.perform(plan.commands) }
        return plan
    }

    /// A space's kept tree, depth first, as "depth|title|address" (no address for a folder).
    func outline(_ state: BrowserState, _ space: SpaceID) -> [String] {
        var lines: [String] = []
        func walk(_ parent: NodeID?, _ depth: Int) {
            for node in state.children(of: .kept(space), parent: parent) {
                lines.append("\(depth)|\(node.title)" + (node.url.map { "|\($0.absoluteString)" } ?? ""))
                if node.kind == .folder { walk(node.id, depth + 1) }
            }
        }
        walk(nil, 0)
        return lines
    }

    // MARK: Identity across versions

    /// The IDs one import gives its space, folders and tabs, for a profile with a fixed ID. A re-import
    /// recognizes what an earlier one added only through these, so they may not change between versions.
    @Test func theIDsAnImportGivesArePinned() throws {
        let store = try LoonStore(url: dir.database)
        let profile = ProfileID(UUID(uuidString: "6A1E2C3D-0000-4000-8000-00000000A4C1")!)
        try store.perform(.createProfile(id: profile, name: "Pinned"))
        let plan = try importText("""
            - https://example.test/top
            # Space
            - [A](https://example.test/a)
            - https://example.test/a
            ## Sub
            - https://example.test/b
            # Space
            - https://example.test/c

            """, into: store, profile: profile)
        let space = plan.spaceID
        var ids: [String] = ["space|\(space.rawValue.uuidString)"]
        func walk(_ parent: NodeID?) {
            for node in store.state.children(of: .kept(space), parent: parent) {
                ids.append("\(node.url?.absoluteString ?? node.title)|\(node.id.rawValue.uuidString)")
                if node.kind == .folder { walk(node.id) }
            }
        }
        walk(nil)
        #expect(ids == [
            "space|1363000F-5F3E-856D-83A7-B02CF4DDE94A",
            "https://example.test/top|993A2247-3A08-8E88-8961-FB58618B1222",
            "Space|0ECA64E5-0BA3-8557-B2BF-1ED17BBFAEEE",
            "https://example.test/a|AEE53C77-3462-8213-97FC-83B71A1A7C44",
            "https://example.test/a|F765D699-9691-8BB9-BC54-5DC0DED06774",
            "Sub|3CCF9A4D-2336-8AAC-81DC-AC0636463A1B",
            "https://example.test/b|7B45E9C8-339E-86E3-9FC0-34BDBD345426",
            "Space|6182F9CB-5852-8932-A7D5-17C3B67A1555",
            "https://example.test/c|92FB19C5-2870-8010-97E2-815104848601",
        ])
        store.close()
    }

    // MARK: Newer exports

    /// Arc's export can list two sections with the same name. Each is matched by its name and how many
    /// same-named sections came before it, so when Arc drops or reorders one of them, a later import
    /// puts the other's new links into the wrong folder. Pinned as a known limitation (docs/import.md):
    /// a change here must be deliberate.
    @Test func knownLimitationSameNamedSectionsAreMatchedByOrder() throws {
        let store = try LoonStore(url: dir.database)
        let first = try importText("""
            # Space
            ## Pinned
            - https://example.test/home-1
            ## Pinned
            - https://example.test/work-1

            """, into: store)
        // The first "Pinned" section is gone and the second gained a link.
        let plan = try importText("""
            # Space
            ## Pinned
            - https://example.test/work-1
            - https://example.test/work-2

            """, into: store)
        #expect(plan.linksToAdd == 2)
        #expect(plan.alreadyImported == 2, "the two folders")
        #expect(outline(store.state, first.spaceID) == [
            "0|Space",
            "1|Pinned",
            "2||https://example.test/home-1",
            "2||https://example.test/work-1",
            "2||https://example.test/work-2",
            "1|Pinned",
            "2||https://example.test/work-1",
        ], "work-1 now appears twice and work-2 went into the first folder")
        store.close()
    }

    /// Titles are not part of what identifies a link: one Arc retitled is already in Loon and keeps
    /// the title it has there, and one the person renamed in Loon keeps that name.
    @Test func aRetitledLinkKeepsItsTitleInLoon() throws {
        let store = try LoonStore(url: dir.database)
        let first = try importText("# Space\n- [Old name](https://example.test/a)\n- [Mine](https://example.test/b)\n", into: store)
        let renamed = try #require(store.state.nodes.values.first { $0.title == "Mine" })
        try store.perform(.setCustomTitle(renamed.id, "Renamed in Loon"))
        let plan = try importText("# Space\n- [New name](https://example.test/a)\n- [Theirs](https://example.test/b)\n", into: store)
        #expect(plan.isEmpty)
        #expect(plan.alreadyImported == 3)
        #expect(store.state.children(of: .kept(first.spaceID)).first.map { store.state.children(ofFolder: $0.id).map(\.displayTitle) }
                == ["Old name", "Renamed in Loon"])
        store.close()
    }

    /// The same heading saved with a decomposed accent instead of a precomposed one is different text
    /// to the import, as a renamed heading is: what is under it is added again. Pinned, not changed:
    /// nothing shows that Arc or a text editor rewrites a file's normalization.
    @Test func knownLimitationAHeadingInAnotherUnicodeNormalizationIsNew() throws {
        let store = try LoonStore(url: dir.database)
        let first = try importText("# Caf\u{E9}\n- https://example.test/a\n", into: store)
        let plan = try importText("# Cafe\u{301}\n- https://example.test/a\n", into: store)
        #expect(plan.foldersToAdd == 1)
        #expect(plan.linksToAdd == 1)
        let folders = store.state.children(of: .kept(first.spaceID))
        #expect(folders.map { Array($0.title.utf8) } == [Array("Caf\u{E9}".utf8), Array("Cafe\u{301}".utf8)])
        store.close()
    }

    // MARK: Files cut short or at the limit

    /// A file cut off part way: inside a multi-byte character it is not UTF-8 and is refused whole; in
    /// a `[title](address` link the line is skipped and listed; in a heading or a bare address, what is
    /// left is a valid heading or address and is imported as such, because nothing in the file says it
    /// was cut. That last case is a known limitation of a format without an end marker.
    @Test func aFileCutShortIsRefusedSkippedOrReadAsWhatIsLeft() throws {
        let whole = "# Work\n- [Wiki](https://wiki.example.test/start)\n# Café\n- https://example.test/reading-list\n"
        let bytes = Array(whole.utf8)
        let cafe = bytes.firstIndex(of: 0xC3)!
        #expect(throws: ArcImport.Rejection.notUTF8) { try ArcImport.parse(Data(bytes[...cafe])) }

        let midLink = try ArcImport.parse(Data("# Work\n- [Wiki](https://wiki.example.test/sta".utf8))
        #expect(midLink.linkCount == 0)
        #expect(midLink.skipped == [ArcImport.SkippedLine(line: 2, reason: .notALink, excerpt: "- [Wiki](https://wiki.example.test/sta")])

        let midHeading = try ArcImport.parse(Data("# Work\n- [Wiki](https://wiki.example.test/start)\n# Ca".utf8))
        #expect(midHeading.folders.map(\.title) == ["Work", "Ca"])

        let midAddress = try ArcImport.parse(Data("# Work\n- https://wiki.exam".utf8))
        #expect(midAddress.folders.first?.links.map(\.url.absoluteString) == ["https://wiki.exam"])
    }

    /// The size limit counts bytes: a file of exactly 4 MB imports, one byte more is refused.
    @Test func theSizeLimitIsExactInBytes() throws {
        // Padded with lines of spaces, each shorter than the line limit.
        var file = Data("- https://example.test/a\n".utf8)
        let line = Data(repeating: 0x20, count: 60_000) + Data([0x0A])
        while file.count + line.count <= ArcImport.maximumFileSize { file += line }
        file += Data(repeating: 0x20, count: ArcImport.maximumFileSize - file.count)
        #expect(file.count == ArcImport.maximumFileSize)
        #expect(try ArcImport.parse(file).linkCount == 1)
        #expect(throws: ArcImport.Rejection.tooLarge) { try ArcImport.parse(file + Data([0x20])) }
    }

    // MARK: Failure and the bytes on disk

    /// An import that fails part way is tried again after a relaunch: the second attempt plans the
    /// whole file again, as if the first had never happened, and the result survives another reopen.
    @Test func aFailedImportTriedAgainAfterARelaunchImportsEverything() throws {
        let text = "# Space\n- https://example.test/a\n## Sub\n- https://example.test/b\n- https://example.test/c\n"
        let store = try LoonStore(url: dir.database)
        let tab = try store.openTab("mine")
        let before = store.state
        let plan = try ArcImport.plan(ArcImport.parse(Data(text.utf8)), into: store.profile, state: store.state)
        var writes = 0
        store.afterEachWrite = {
            writes += 1
            return writes == 3 ? .database(code: SQLITE_IOERR, message: "write failed (simulated)") : nil
        }
        #expect(throws: CoreError.self) { try store.perform(plan.commands) }
        store.afterEachWrite = nil
        store.close()

        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.state == before)
        let retry = try importText(text, into: reopened)
        #expect(retry.alreadyImported == 0)
        #expect(retry.linksToAdd == 3 && retry.foldersToAdd == 2 && retry.createsSpace)
        let saved = reopened.state
        reopened.close()
        let again = try LoonStore(url: dir.database)
        #expect(again.state == saved)
        #expect(again.state.nodes[tab] != nil)
        #expect(outline(again.state, retry.spaceID) == [
            "0|Space",
            "1||https://example.test/a",
            "1|Sub",
            "2||https://example.test/b",
            "2||https://example.test/c",
        ])
        again.close()
    }

    /// A user name and password in an address never reach the library file, its journal or its
    /// shared memory, as bytes, not only as rows.
    @Test func aPasswordInAnAddressNeverReachesTheLibraryFiles() throws {
        let store = try LoonStore(url: dir.database)
        let plan = try importText("# Space\n- https://reader:hunter2-arc@intranet.example.test/wiki\n", into: store)
        #expect(plan.removedUserInfo == 1)
        let files = try FileManager.default.contentsOfDirectory(at: dir.url, includingPropertiesForKeys: nil)
        #expect(files.contains { $0.lastPathComponent == dir.database.lastPathComponent })
        for file in files {
            #expect(try Data(contentsOf: file).range(of: Data("hunter2-arc".utf8)) == nil, "\(file.lastPathComponent)")
        }
        store.close()
        for file in try FileManager.default.contentsOfDirectory(at: dir.url, includingPropertiesForKeys: nil) {
            #expect(try Data(contentsOf: file).range(of: Data("hunter2-arc".utf8)) == nil, "\(file.lastPathComponent) after closing")
        }
    }
}
