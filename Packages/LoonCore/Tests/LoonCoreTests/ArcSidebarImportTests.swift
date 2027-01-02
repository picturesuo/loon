// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// One click brings a person's Arc sidebar into Loon from Arc's own saved files, and Undo takes it back (the
/// one-click Arc import asked for when Loon set out to replace Arc). Every Arc folder here is invented
/// (`ArcFolderFixture`), and every read goes through a file access that fails the test if it reaches outside
/// the fixture, Arc's real folder above all.
@MainActor
@Suite struct ArcSidebarImportTests {
    let dir: TempDirectory
    let arc: URL
    let scratch: URL
    let reads = ReadLog()

    init() throws {
        dir = try TempDirectory()
        arc = dir.url.appending(path: "Arc", directoryHint: .isDirectory)
        scratch = dir.url.appending(path: "scratch", directoryHint: .isDirectory)
    }

    /// Paths the reader asked for.
    final class ReadLog: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        func add(_ url: URL) { lock.withLock { paths.append(url.standardizedFileURL.path(percentEncoded: false)) } }
        var all: [String] { lock.withLock { paths } }
    }

    /// Disk access confined to the fixture: a path outside `arc`, or inside the real Arc folder, fails the test.
    var access: ArcSidebarImport.FileAccess {
        let root = arc.standardizedFileURL.path(percentEncoded: false)
        let real = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Arc").standardizedFileURL.path(percentEncoded: false)
        let log = reads
        @Sendable func check(_ url: URL) throws {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            log.add(url)
            if path.hasPrefix(real) || !path.hasPrefix(root) {
                Issue.record("the import reached outside the fixture: \(path)")
                throw CocoaError(.fileReadNoPermission)
            }
        }
        let disk = ArcSidebarImport.FileAccess.disk
        return .init(size: { try check($0); return try disk.size($0) },
                     contents: { try check($0); return try disk.contents($0) },
                     copy: { try check($0); try disk.copy($0, $1) })
    }

    func read(_ fixture: ArcFolderFixture = .standard()) throws -> ArcSidebarImport.Library {
        try? FileManager.default.removeItem(at: arc)
        try fixture.write(to: arc)
        return try ArcSidebarImport.read(folder: arc, scratch: scratch, access: access)
    }

    /// A list's tree, depth first, as "depth|kind|shown title|address".
    func outline(_ container: Container, in state: BrowserState) -> [String] {
        var lines: [String] = []
        func walk(_ parent: NodeID?, _ depth: Int) {
            for node in state.children(of: container, parent: parent) {
                lines.append("\(depth)|\(node.kind.rawValue)|\(node.displayTitle)|\(node.url?.absoluteString ?? "")")
                if node.kind == .folder { walk(node.id, depth + 1) }
            }
        }
        walk(nil, 0)
        return lines
    }

    /// The last space so named in sidebar order: a new library's own first space is also called "Home", and it
    /// comes before every imported one.
    func space(named name: String, in state: BrowserState) throws -> Space {
        try #require(state.orderedProfiles.flatMap { state.spaces(in: $0.id) }.last { $0.name == name })
    }

    // MARK: Decoding

    @Test func decodingReadsAlternatingListsBothContainerFormsAndBothProfileForms() throws {
        let library = try read()
        let sidebar = library.sidebar
        // Synced order, not the order of the `spaces` list.
        #expect(sidebar.spaces.map(\.id) == ["S1", "S2", "S3"])
        #expect(sidebar.spaces.map(\.title) == ["Home", "Reading", "Clients"])
        #expect(sidebar.spaces.map(\.profile) == [.default, .default, .custom(directory: "Profile 1")])
        #expect(sidebar.spaces.map(\.pinnedContainerID) == ["S1-pin", "S2-pin", "S3-pin"])
        #expect(sidebar.spaces.map(\.unpinnedContainerID) == ["S1-today", "S2-today", "S3-today"])
        // emoji_v2 as text, Arc's symbol `star` as the system's, and emoji as a code point (U+1F4BC).
        #expect(sidebar.spaces.map(\.icon) == ["🏠", "star.fill", "💼"])
        // Extended sRGB 1.2, 0.5, -0.1 clamped into range.
        #expect(sidebar.spaces[0].color == RGBAColor(red: 1, green: 0.5, blue: 0))
        #expect(sidebar.spaces[1].color == nil)
        #expect(sidebar.favorites == [.init(profile: .default, containerID: "FAV-D"),
                                      .init(profile: .custom(directory: "Profile 1"), containerID: "FAV-W")])
        #expect(sidebar.items["F1"]?.kind == .folder)
        #expect(sidebar.items["E1"]?.kind == .other("easel"))
        #expect(sidebar.items["W1"]?.kind == .other("welcomeToArc"))
        #expect(sidebar.items["SPLIT-B"]?.kind == .split(widths: [2, 1, 1]))
        #expect(sidebar.items["SPLIT-A"]?.kind == .split(widths: nil))
        #expect(sidebar.items["T1"]?.title == "Docs")
        #expect(library.profileNames == ["Default": "Personal", "Profile 1": "Work"])
        #expect(library.archive.map(\.id) == ["AR1", "AR2", "AR3", "AR4"])
        #expect(library.archive.map(\.spaceID) == ["S1", "S3", nil, "S1"])
        #expect(library.archive.map(\.closedByPerson) == [true, false, false, true])
        // Grouped by site: 5 + 3 visits and 2 + 1 typed for youtube; chrome:// is not a web page.
        let sites = try #require(library.sites[.default])
        #expect(sites.map(\.site) == ["https://www.youtube.com", "https://news.example.test"])
        #expect(sites.first?.visitCount == 8)
        #expect(sites.first?.typedCount == 3)
        #expect(sites.first?.lastVisit == ArcSidebarImport.chromiumDate(microseconds: 13_400_000_100_000_000))
        #expect(library.sites[.custom(directory: "Profile 1")] == nil)
        #expect(library.unreadableFiles.isEmpty)
        // The history copy is gone.
        #expect((try? FileManager.default.contentsOfDirectory(atPath: scratch.path(percentEncoded: false)))?.isEmpty ?? true)
    }

    @Test func missingOptionalKeysAndFilesAreToleratedAndArcsOwnFolderIsNeverReached() throws {
        var fixture = ArcFolderFixture()
        fixture.spaces = [["id": "S", "profile": ArcFolderFixture.defaultProfile, "containerIDs": ["pinned", "P"]]]
        fixture.items = [["id": "P", "childrenIds": ["T", "X"]],
                         ["id": "T", "data": ["tab": ["savedURL": "https://only.example.test/"]]],
                         ["id": "X"]]
        try fixture.write(to: arc)
        for file in [ArcSidebarImport.archiveFile, ArcSidebarImport.localStateFile] {
            try FileManager.default.removeItem(at: arc.appending(path: file))
        }
        let library = try ArcSidebarImport.read(folder: arc, scratch: scratch, access: access)
        #expect(library.sidebar.spaces.first?.title == "Space")
        #expect(library.sidebar.spaces.first?.unpinnedContainerID == nil)
        #expect(library.sidebar.items["T"]?.kind == .tab(url: "https://only.example.test/", title: "", lastActiveAt: nil))
        #expect(library.archive.isEmpty && library.profileNames.isEmpty && library.sites.isEmpty)
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        #expect(!reads.all.isEmpty)
        #expect(reads.all.allSatisfy { $0.hasPrefix(arc.standardizedFileURL.path(percentEncoded: false)) && !$0.hasPrefix(home + "Library/Application Support/Arc") })
    }

    @Test func refusedFoldersSayWhyAndReadNothingMore() throws {
        func rejection(_ body: () throws -> Void) -> ArcSidebarImport.Rejection? {
            do { try body() } catch let error as ArcSidebarImport.Rejection { return error } catch { return nil }
            return nil
        }
        // No sidebar file.
        try FileManager.default.createDirectory(at: arc, withIntermediateDirectories: true)
        #expect(rejection { _ = try ArcSidebarImport.read(folder: arc, scratch: scratch, access: access) } == .noSidebar)
        // A file cut off mid-write.
        let whole = try ArcFolderFixture.standard().sidebarData()
        try whole.prefix(whole.count / 2).write(to: arc.appending(path: ArcSidebarImport.sidebarFile))
        #expect(rejection { _ = try ArcSidebarImport.read(folder: arc, scratch: scratch, access: access) } == .notReadable)
        // JSON without a sidebar.
        try Data(#"{"sidebar":{"containers":[{"global":{}}]}}"#.utf8).write(to: arc.appending(path: ArcSidebarImport.sidebarFile))
        #expect(rejection { _ = try ArcSidebarImport.read(folder: arc, scratch: scratch, access: access) } == .notASidebar)
        // Too many items.
        var many = ArcFolderFixture()
        many.spaces = [["id": "S", "containerIDs": ["pinned", "P"]]]
        many.items = (0...ArcSidebarImport.maximumItems).map { ["id": "I\($0)"] }
        #expect(rejection { _ = try ArcSidebarImport.decodeSidebar(try many.sidebarData()) } == .tooManyItems)
        // Larger than the limit, by its size alone: nothing is read.
        let contentsRead = ReadLog()
        let large = ArcSidebarImport.FileAccess(size: { _ in ArcSidebarImport.maximumFileSize + 1 },
                                                contents: { contentsRead.add($0); return Data() }, copy: { _, _ in })
        #expect(rejection { _ = try ArcSidebarImport.read(folder: arc, scratch: scratch, access: large) } == .tooLarge)
        #expect(contentsRead.all.isEmpty)
        // macOS refusing the folder.
        let denied = ArcSidebarImport.FileAccess(size: { _ in throw CocoaError(.fileReadNoPermission) },
                                                 contents: { _ in Data() }, copy: { _, _ in })
        #expect(rejection { _ = try ArcSidebarImport.read(folder: arc, scratch: scratch, access: denied) } == .accessDenied)
        #expect(ArcSidebarImport.hasSidebar(folder: arc, access: denied), "refused is not missing")
        #expect(ArcSidebarImport.hasSidebar(folder: arc))
        #expect(!ArcSidebarImport.hasSidebar(folder: arc.appending(path: "nowhere")))
    }

    // MARK: Planning and importing

    @Test func theImportBringsEveryProfileSpaceAndItemOverItemByItemInOneCommit() throws {
        let library = try read()
        let store = try LoonStore(url: dir.database)
        let home = store.profile
        let homeSpace = store.space
        let plan = try ArcSidebarImport.plan(library, into: home, state: store.state)
        try store.performArcImport(plan.commands, siteVisits: plan.siteVisits)
        let state = store.state

        // Arc's Default profile went into the library's profile; Profile 1 became "Work", named as in Local State.
        #expect(state.orderedProfiles.map(\.name) == [state.profiles[home]!.name, "Work"])
        let work = state.orderedProfiles[1].id
        #expect(state.spaces(in: home).map(\.name) == [state.spaces[homeSpace]!.name, "Home", "Reading"])
        #expect(state.spaces(in: work).map(\.name) == ["Clients"])
        let s1 = try space(named: "Home", in: state), s2 = try space(named: "Reading", in: state)
        let s3 = try space(named: "Clients", in: state)
        #expect([s1.icon, s2.icon, s3.icon] == ["🏠", "star.fill", "💼"])
        #expect(s1.settings.accent == RGBAColor(red: 1, green: 0.5, blue: 0))
        #expect(s2.settings.accent == SpaceSettings().accent)
        #expect(plan.firstSpaceID == s1.id)

        // Pinned: folders five deep, a custom title, an address without its user name and password; the arc:
        // address, the easel and the unknown kind left out. Both spaces' pins are one list, in the spaces' order.
        #expect(outline(.kept(home), in: state) == [
            "0|folder|Projects|", "1|folder|Loon|", "2|folder|Design|", "3|folder|Sidebar|", "4|folder|Rows|",
            "5|tab|Row spacing|https://deep.example.test/rows",
            "0|tab|Docs|https://docs.example.test/start",
            "0|tab|Wiki|https://intranet.example.test/wiki",
            "0|tab|News|https://news.example.test/a",
        ])
        let docs = try #require(state.nodes.values.first { $0.customTitle == "Docs" })
        #expect(docs.title == "Getting started" && docs.homeURL == docs.url)
        // Today: in Arc's order, each split's tabs where the split was.
        #expect(outline(.temporary(s1.id), in: state).map { $0.split(separator: "|")[2] } == [
            "Inbox", "A one", "A two", "B one", "B two", "B three", "Week"])
        #expect(outline(.temporary(s2.id), in: state) == ["0|tab|Post|https://blog.example.test/post"])
        #expect(outline(.kept(work), in: state) == ["0|folder|Acme|", "1|tab|Board|https://acme.example.test/board"])
        #expect(outline(.favorites(home), in: state) == ["0|tab|Music|https://music.example.test/", "0|tab|Chat|https://chat.example.test/"])
        #expect(outline(.favorites(work), in: state) == ["0|tab|Tracker|https://tracker.example.test/"])

        // The most recently active split (B, whose first tab was active last) is the space's split, at 2:1:1.
        let split = try #require(state.splitViews[s1.id])
        #expect(split.members.map { state.nodes[$0]!.title } == ["B one", "B two", "B three"])
        #expect(split.widths == [0.5, 0.25, 0.25])

        // Archive: the three web pages, in the profile of their space; the Little Arc one in the first space.
        let archived = state.archiveEntries(in: home).map { "\($0.title)|\(state.spaces[$0.spaceID!]!.name)|\($0.reason)" }
        #expect(archived == ["Closed one|Home|closed", "Little one|Home|idle"])
        #expect(state.archiveEntries(in: work).map { "\($0.title)|\(state.spaces[$0.spaceID!]!.name)|\($0.reason)" } == ["Idle one|Clients|idle"])
        #expect(state.archiveEntries(in: home).first?.archivedAt == Date(timeIntervalSinceReferenceDate: ArcFolderFixture.newer))

        // Visited sites: typing "you" completes YouTube from the first minute.
        #expect(store.siteCompletion(for: "you", in: home)?.text == "youtube.com")
        #expect(store.siteVisits[work] == nil)
        #expect(store.answeredArcOffer)

        #expect(plan.counts == {
            var c = ArcSidebarImport.Counts()
            c.profiles = 1; c.spaces = 3; c.favorites = 3; c.pinnedTabs = 5; c.folders = 6; c.todayTabs = 8
            c.splits = 2; c.archived = 3; c.sites = 2; c.notWebPages = 2; c.removedUserInfo = 1
            c.skippedKinds = ["easel": 1, "welcomeToArc": 1]
            return c
        }())

        // The library reads back the same.
        store.close()
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.state == state)
        #expect(reopened.answeredArcOffer)
        #expect(reopened.siteCompletion(for: "you", in: home)?.text == "youtube.com")
        reopened.close()
    }

    /// The accepted plan for one pinned list in every space: a page two Arc spaces both pin is pinned once, its repeat is
    /// in Archived tabs, and a split that showed the repeat shows the tab that stays.
    @Test func aPagePinnedInTwoArcSpacesIsPinnedOnceAndItsSplitFollows() throws {
        var fixture = ArcFolderFixture.standard()
        let pins = try #require(fixture.items.firstIndex { $0["id"] as? String == "S2-pin" })
        fixture.items[pins] = ArcFolderFixture.container("S2-pin", space: "S2", ["T4", "SPLIT-P"])
        fixture.items += [
            ArcFolderFixture.split("SPLIT-P", ["TP1", "TP2"], parent: "S2-pin"),
            ArcFolderFixture.tab("TP1", "https://docs.example.test/start", "Getting started", parent: "SPLIT-P"),
            ArcFolderFixture.tab("TP2", "https://notes.example.test/", "Notes", parent: "SPLIT-P"),
        ]
        let store = try LoonStore(url: dir.database)
        defer { store.close() }
        let home = store.profile, before = store.state
        let plan = try ArcSidebarImport.plan(try read(fixture), into: home, state: before)
        try store.performArcImport(plan.commands, siteVisits: plan.siteVisits)

        let state = store.state, reading = try space(named: "Reading", in: state).id
        #expect(outline(.kept(home), in: state).filter { $0.hasPrefix("0|tab") } == [
            "0|tab|Docs|https://docs.example.test/start",
            "0|tab|Wiki|https://intranet.example.test/wiki",
            "0|tab|News|https://news.example.test/a",
            "0|tab|Notes|https://notes.example.test/",
        ])
        #expect(state.archiveEntries(in: home).filter { $0.spaceID == reading }.map(\.url) == [URL(string: "https://docs.example.test/start")!])
        #expect(state.splitViews[reading]?.members.map { state.nodes[$0]?.displayTitle } == ["Docs", "Notes"])

        try store.perform(plan.undo.commands(for: store.state))
        #expect(store.state == before)
    }

    @Test func aFailedWriteLeavesTheLibraryAndItsFileAsTheyWere() throws {
        let library = try read()
        let store = try LoonStore(url: dir.database)
        let before = store.state
        let dump = try logicalDump(dir.database)
        let plan = try ArcSidebarImport.plan(library, into: store.profile, state: store.state)
        var writes = 0
        store.afterEachWrite = {
            writes += 1
            return writes == 20 ? CoreError.database(code: 1, message: "disk full") : nil
        }
        #expect(throws: CoreError.self) { try store.performArcImport(plan.commands, siteVisits: plan.siteVisits) }
        #expect(store.state == before)
        #expect(store.siteVisits.isEmpty)
        #expect(!store.answeredArcOffer)
        store.afterEachWrite = nil
        #expect(try logicalDump(dir.database) == dump)
        store.close()
    }

    @Test func importingAgainAddsNothingAndANewerFolderAddsOnlyWhatIsNewUnderMovedAndRenamedParents() throws {
        let store = try LoonStore(url: dir.database)
        let home = store.profile
        let first = try ArcSidebarImport.plan(try read(), into: home, state: store.state)
        try store.performArcImport(first.commands, siteVisits: first.siteVisits)
        let imported = store.state

        let again = try ArcSidebarImport.plan(try read(), into: home, state: store.state)
        #expect(again.commands.isEmpty)
        #expect(again.counts.alreadyImported == first.counts.sidebarItems + first.counts.archived)
        try store.performArcImport(again.commands, siteVisits: again.siteVisits)
        #expect(store.state == imported)

        // The person moves "Design" (with everything in it) to the end of the kept list and renames it, renames "Projects",
        // and deletes the Inbox tab.
        let s2 = try space(named: "Reading", in: store.state)
        let design = try #require(store.state.nodes.values.first { $0.title == "Design" })
        let projects = try #require(store.state.nodes.values.first { $0.title == "Projects" })
        let inbox = try #require(store.state.nodes.values.first { $0.title == "Inbox" })
        try store.perform([.move([design.id], to: Location(.kept(home))), .renameFolder(design.id, title: "Look"),
                           .renameFolder(projects.id, title: "Work things"), .deleteNode(inbox.id)])
        let settled = store.state

        // Arc since then: a tab in Design, one in Projects, a new space, a new Today tab.
        var newer = ArcFolderFixture.standard()
        newer.items += [ArcFolderFixture.tab("T-new-design", "https://new.example.test/design", "New design", parent: "F3"),
                        ArcFolderFixture.tab("T-new-projects", "https://new.example.test/projects", "New project", parent: "F1"),
                        ArcFolderFixture.container("S4-pin", space: "S4", ["T-new-space"]),
                        ArcFolderFixture.tab("T-new-space", "https://new.example.test/space", "New space tab", parent: "S4-pin"),
                        ArcFolderFixture.tab("T-new-today", "https://new.example.test/today", "New today", parent: "S2-today")]
        func appendChild(_ child: String, to parent: String) {
            let index = newer.items.firstIndex { ($0["id"] as? String) == parent }!
            newer.items[index]["childrenIds"] = (newer.items[index]["childrenIds"] as! [String]) + [child]
        }
        appendChild("T-new-design", to: "F3")
        appendChild("T-new-projects", to: "F1")
        appendChild("T-new-today", to: "S2-today")
        newer.spaces.append(["id": "S4", "title": "Later", "profile": ArcFolderFixture.defaultProfile,
                             "containerIDs": ["pinned", "S4-pin"]])
        newer.order.append("S4")

        let plan = try ArcSidebarImport.plan(try read(newer), into: home, state: store.state)
        try store.performArcImport(plan.commands, siteVisits: plan.siteVisits)
        let state = store.state
        #expect(plan.counts.spaces == 1 && plan.counts.pinnedTabs == 3 && plan.counts.todayTabs == 2 && plan.counts.folders == 0)
        // Under Design where it now is, renamed; and at the end of Projects, renamed; the new space's pin at the end.
        #expect(outline(.kept(home), in: state) == [
            "0|folder|Work things|", "1|folder|Loon|", "1|tab|New project|https://new.example.test/projects",
            "0|tab|Docs|https://docs.example.test/start",
            "0|tab|Wiki|https://intranet.example.test/wiki",
            "0|tab|News|https://news.example.test/a",
            "0|folder|Look|", "1|folder|Sidebar|", "2|folder|Rows|", "3|tab|Row spacing|https://deep.example.test/rows",
            "1|tab|New design|https://new.example.test/design",
            "0|tab|New space tab|https://new.example.test/space",
        ])
        let s1 = try space(named: "Home", in: state)
        // The deleted Inbox came back, at the end: its parent, Today, is still there.
        #expect(outline(.temporary(s1.id), in: state).last?.contains("|Inbox|") == true)
        #expect(outline(.temporary(s2.id), in: state).map { $0.split(separator: "|")[2] } == ["Post", "New today"])
        // Nothing the person had was moved, renamed or removed.
        for (id, node) in settled.nodes { #expect(state.nodes[id] == node) }
        for (id, space) in settled.spaces { #expect(state.spaces[id] == space) }
        store.close()
    }

    /// An import never puts anything in a one-space folder of the same name, which would hide it from the space it came
    /// for. What an earlier import's folder took stays with that folder, whose space cannot hold another space's split.
    @Test func nothingJoinsAOneSpaceFolderOfTheSameName() throws {
        let store = try LoonStore(url: dir.database)
        defer { store.close() }
        let home = store.profile, own = try store.folder("Projects")
        try store.perform(.setFolderSpace(own, store.space))
        let first = try ArcSidebarImport.plan(try read(), into: home, state: store.state)
        try store.performArcImport(first.commands, siteVisits: first.siteVisits)
        #expect(store.state.children(ofFolder: own).isEmpty)
        #expect(store.state.nodes.values.count { $0.title == "Projects" && $0.parentID == nil } == 2)
        let design = try #require(store.state.nodes.values.first { $0.title == "Design" })
        #expect(!store.state.children(ofFolder: design.id).isEmpty)

        // The imported folder is kept to Loon's first space, and Arc has a new split in it since.
        var top = design
        while let parent = top.parentID { top = store.state.nodes[parent]! }
        try store.perform([.setFolderSpace(top.id, store.state.spaces(in: home)[0].id)]
                          + store.state.splitViews.keys.map { .setSplitView($0, nil) })
        var newer = ArcFolderFixture.standard()
        let folder = try #require(newer.items.firstIndex { $0["id"] as? String == "F3" })
        newer.items[folder]["childrenIds"] = (newer.items[folder]["childrenIds"] as! [String]) + ["SPLIT-N"]
        newer.items += [ArcFolderFixture.split("SPLIT-N", ["TN1", "TN2"], parent: "F3"),
                        ArcFolderFixture.tab("TN1", "https://new.example.test/one", "One", parent: "SPLIT-N"),
                        ArcFolderFixture.tab("TN2", "https://new.example.test/two", "Two", parent: "SPLIT-N")]
        let plan = try ArcSidebarImport.plan(try read(newer), into: home, state: store.state)
        #expect(plan.counts.splits == 1)
        try store.performArcImport(plan.commands, siteVisits: plan.siteVisits)
        #expect(store.state.children(ofFolder: design.id).suffix(2).map(\.title) == ["One", "Two"])
        #expect(store.state.splitViews.isEmpty)
    }

    @Test func undoRestoresTheLibraryExactlyAndKeepsVisitedSites() throws {
        let store = try LoonStore(url: dir.database)
        let home = store.profile
        try store.perform([.createSpace(profileID: home, name: "Mine"), .openTab(url: page("mine"), at: Location(.temporary(store.space)))])
        // Kept already: a folder and a page Arc has too, and one it does not.
        let projects = NodeID()
        try store.perform([.createFolder(id: projects, title: "Projects", at: Location(.kept(home))),
                           .openTab(url: page("own"), at: Location(.kept(home), parent: projects)),
                           .openTab(url: URL(string: "https://docs.example.test/start")!, at: Location(.kept(home)))])
        let before = store.state
        let plan = try ArcSidebarImport.plan(try read(), into: home, state: store.state)
        try store.performArcImport(plan.commands, siteVisits: plan.siteVisits)
        // The window shows the first imported space, and the person closes a Today tab before choosing Undo.
        try store.perform(.selectSpace(plan.firstSpaceID!))
        let mail = try #require(store.state.nodes.values.first { $0.title == "Inbox" })
        try store.perform(.closeTab(mail.id))

        try store.perform(plan.undo.commands(for: store.state))
        #expect(store.state == before)
        #expect(store.pendingProfileRemovals == Set(plan.createdProfiles))
        #expect(store.siteCompletion(for: "you", in: home)?.text == "youtube.com")
        store.close()
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.state == before)
        reopened.close()
    }

    /// Intent: a space imported before Loon knew Arc's symbols shows its Arc icon, and an icon a person set in
    /// Loon is never replaced.
    @Test func spacesAnEarlierImportLeftWithoutAnIconGetArcsOnceAndNoOtherIconChanges() throws {
        var store = try LoonStore(url: dir.database)
        let plan = try ArcSidebarImport.plan(try read(), into: store.profile, state: store.state)
        try store.performArcImport(plan.commands, siteVisits: plan.siteVisits)
        let home = try space(named: "Home", in: store.state).id, reading = try space(named: "Reading", in: store.state).id
        let clients = try space(named: "Clients", in: store.state).id
        let complete = store.state
        #expect(try !store.awaitsArcSpaceIcons(), "every space has its icon")
        // As an earlier build left Reading, in the first profile, and Clients, in the one Arc's profile became.
        try store.perform([.setSpaceIcon(reading, icon: nil), .setSpaceIcon(clients, icon: nil), .setSpaceIcon(home, icon: "leaf")])
        store.close()

        store = try LoonStore(url: dir.database)
        #expect(try store.awaitsArcSpaceIcons())
        let earlierReads = reads.all.count
        let sidebar = try ArcSidebarImport.readSidebar(folder: arc, access: access)
        #expect(Set(reads.all.dropFirst(earlierReads)) == [arc.standardizedFileURL.path(percentEncoded: false) + "StorableSidebar.json"])
        try store.giveArcSpacesTheirIcons(from: sidebar)
        #expect([home, reading, clients].map { store.state.spaces[$0]?.icon } == ["leaf", "star.fill", "💼"])
        #expect(store.state.nodes == complete.nodes && store.state.archive == complete.archive)

        // Once: a space made since without an icon never sends Loon back to Arc's file.
        try store.perform(.createSpace(id: SpaceID(), profileID: store.profile, name: "Own", icon: nil))
        store.close()
        store = try LoonStore(url: dir.database)
        #expect(try !store.awaitsArcSpaceIcons())
        store.close()
    }

    @Test func aLibraryThatNeverBroughtArcOverNeverWaitsForItsIcons() throws {
        let store = try LoonStore(url: dir.database)
        try store.perform(.createSpace(id: SpaceID(), profileID: store.profile, name: "Own", icon: nil))
        #expect(try !store.awaitsArcSpaceIcons())
        try store.declineArcOffer()
        #expect(try !store.awaitsArcSpaceIcons())
        store.close()
    }

    @Test func aProfileStillBeingRemovedIsLeftOutAndCounted() throws {
        let store = try LoonStore(url: dir.database)
        let library = try read()
        let first = try ArcSidebarImport.plan(library, into: store.profile, state: store.state)
        try store.performArcImport(first.commands, siteVisits: first.siteVisits)
        try store.perform(first.undo.commands(for: store.state))
        let plan = try ArcSidebarImport.plan(library, into: store.profile, state: store.state,
                                             reservedProfiles: store.pendingProfileRemovals)
        #expect(plan.counts.skippedProfiles == 1 && plan.counts.profiles == 0)
        try store.performArcImport(plan.commands, siteVisits: plan.siteVisits)
        #expect(store.state.profiles.count == 1)
        // Its archive entry went to the library's own profile instead.
        #expect(store.state.archiveEntries(in: store.profile).map(\.title) == ["Closed one", "Idle one", "Little one"])
        store.close()
    }

    @Test func addArchiveEntriesRefusesWhatTheArchiveCouldNotHold() throws {
        let store = try LoonStore(url: dir.database)
        let other = ProfileID()
        try store.perform(.createProfile(id: other, name: "Other"))
        let tab = try store.openTab("open")
        func entry(id: NodeID = NodeID(), profile: ProfileID? = nil, space: SpaceID? = nil, url: String = "https://example.test/x") -> ArchiveEntry {
            ArchiveEntry(id: id, profileID: profile ?? store.profile, spaceID: space, url: URL(string: url),
                         title: "x", archivedAt: Date(timeIntervalSinceReferenceDate: 1), reason: .closed)
        }
        let before = store.state
        expectError(.duplicateID("archive entry \(tab)")) { () throws(CoreError) in try store.perform(.addArchiveEntries([entry(id: tab)])) }
        let elsewhere = store.state.spaces(in: other)[0].id
        expectError(.invalidLocation("an archive entry's space must be in its profile")) { () throws(CoreError) in
            try store.perform(.addArchiveEntries([entry(space: elsewhere)]))
        }
        expectError(.invalidOperation("only web pages are archived")) { () throws(CoreError) in
            try store.perform(.addArchiveEntries([entry(url: "file:///tmp/x")]))
        }
        #expect(store.state == before)
        let id = NodeID()
        try store.perform(.addArchiveEntries([entry(id: id, space: store.space, url: "https://user:pw@example.test/y")]))
        #expect(store.state.archive[id]?.url?.absoluteString == "https://example.test/y")
        try store.perform(.restoreArchived(id))
        #expect(store.state.nodes[id]?.container == .temporary(store.space))
        store.close()
    }

    /// The optional reminder must survive a restart without keeping the import summary.
    @Test func theMoveReminderIsKeptAcrossOpensUntilForgotten() throws {
        let store = try LoonStore(url: dir.database)
        #expect(store.arcMoveReminder == nil)
        let due = Date(timeIntervalSince1970: 1_797_638_400) // 2026-12-19 00:00 UTC
        try store.setArcMoveReminder(due)
        store.close()
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.arcMoveReminder == due)
        try reopened.setArcMoveReminder(nil)
        reopened.close()
        let again = try LoonStore(url: dir.database)
        #expect(again.arcMoveReminder == nil)
        again.close()
    }

    /// The first-launch welcome shows once per library (the owner's first-launch redo), however far it went.
    @Test func theWelcomeIsRememberedAcrossOpens() throws {
        let store = try LoonStore(url: dir.database)
        #expect(!store.seenWelcome)
        try store.finishWelcome()
        #expect(store.seenWelcome)
        store.close()
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.seenWelcome)
        #expect(!reopened.answeredArcOffer, "finishing the welcome answers no other offer")
        reopened.close()
    }

    @Test func decliningTheOfferIsRememberedAcrossOpens() throws {
        let store = try LoonStore(url: dir.database)
        #expect(!store.answeredArcOffer)
        try store.declineArcOffer()
        store.close()
        let reopened = try LoonStore(url: dir.database)
        #expect(reopened.answeredArcOffer)
        reopened.close()
    }

    // MARK: Size

    /// A sidebar of 10,000 items comes over whole and a second plan adds nothing. It prints each step's time
    /// for docs/import.md rather than asserting one, as the export-file import's size test does: times swing
    /// with whatever else the machine runs.
    @Test func tenThousandItemsImportWholeAndASecondPlanAddsNothing() throws {
        var fixture = ArcFolderFixture()
        fixture.spaces = [["id": "S", "title": "Big", "profile": ArcFolderFixture.defaultProfile,
                           "containerIDs": ["pinned", "P", "unpinned", "U"]]]
        var pinned: [String] = []
        fixture.items = []
        for folder in 0..<100 {
            let children = (0..<99).map { "T\(folder)-\($0)" }
            fixture.items.append(ArcFolderFixture.folder("F\(folder)", "Folder \(folder)", children, parent: "P"))
            for child in children { fixture.items.append(ArcFolderFixture.tab(child, "https://example.test/\(child)", child, parent: "F\(folder)")) }
            pinned.append("F\(folder)")
        }
        fixture.items += [ArcFolderFixture.container("P", space: "S", pinned), ArcFolderFixture.container("U", space: "S", [])]
        try fixture.write(to: arc)
        let store = try LoonStore(url: dir.database)
        let clock = ContinuousClock()
        var library: ArcSidebarImport.Library?
        let reading = try clock.measure { library = try ArcSidebarImport.read(folder: arc, scratch: scratch, access: access) }
        var plan: ArcSidebarImport.Plan?
        let planning = try clock.measure { plan = try ArcSidebarImport.plan(library!, into: store.profile, state: store.state) }
        let commit = try clock.measure { try store.performArcImport(plan!.commands, siteVisits: plan!.siteVisits) }
        var again: ArcSidebarImport.Plan?
        let replan = try clock.measure { again = try ArcSidebarImport.plan(library!, into: store.profile, state: store.state) }
        print("ARC-SIDEBAR-TIMING items=\(plan!.counts.sidebarItems) read=\(reading) plan=\(planning) commit=\(commit) replan=\(replan)")
        #expect(plan!.counts.sidebarItems == 10_000)
        #expect(again!.commands.isEmpty)
        #expect(store.state.nodes.count == 10_000)
        store.close()
    }
}
