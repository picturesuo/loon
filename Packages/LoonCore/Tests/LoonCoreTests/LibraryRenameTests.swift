// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// A library saved under one of Loon's earlier names (folder `Crest` with `crest.sqlite`, or
/// before that folder `CRS` with `crs.sqlite`) is moved to the current ones before the store
/// opens it, keeping every byte of its state; libraries under more than one name, or one another
/// copy is using, are refused with nothing moved.
@MainActor
@Suite struct LibraryRenameTests {
    /// One earlier set of names, as `StorageNames.Legacy` in the shell lists them.
    struct Era: Sendable, CustomTestStringConvertible {
        var folder: String
        var database: String
        var testDescription: String { folder }

        static let crest = Era(folder: "Crest", database: "crest.sqlite")
        static let crs = Era(folder: "CRS", database: "crs.sqlite")
        /// Newest first, as the shell passes them.
        static let all = [crest, crs]
    }

    let home: TempDirectory
    var folder: URL { home.url.appending(path: "Loom", directoryHint: .isDirectory) }
    func folder(_ era: Era) -> URL { home.url.appending(path: era.folder, directoryHint: .isDirectory) }

    init() throws { home = try TempDirectory() }

    func run(defaultFolders: Bool = true, afterStep: ((LibraryRename.Step) -> CoreError?)? = nil) throws(CoreError) {
        let earlier = Era.all.map { LibraryRename.Era(directory: defaultFolders ? folder($0) : nil, database: $0.database) }
        try LibraryRename.run(directory: folder, database: "loom.sqlite", earlier: earlier, afterStep: afterStep)
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    func names(_ url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []).sorted()
    }

    /// Writes a library into `target` as `name` the way an earlier build left it when it was
    /// killed: its latest changes only in the write-ahead log. Returns the state it holds.
    @discardableResult
    func seed(in target: URL, as name: String, space: String = "Studio") throws -> BrowserState {
        let scratch = try TempDirectory()
        let store = try LoonStore(url: scratch.database)
        let folderID = try store.folder("Projects")
        try store.openTab("kept", in: .kept(store.space), parent: folderID)
        try store.perform(.renameSpace(store.space, name: space))
        try store.openTab("temporary")
        let state = store.state
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            try FileManager.default.copyItem(at: scratch.url.appending(path: "loom.sqlite\(suffix)"),
                                             to: target.appending(path: "\(name)\(suffix)"))
        }
        store.close()
        let wal = try Data(contentsOf: target.appending(path: "\(name)-wal"))
        #expect(!wal.isEmpty, "the seeded library keeps changes in its log")
        return state
    }

    /// Per-profile extension packages and the earlier shell's profile record live beside the database.
    func seedProfileFiles(in target: URL) throws -> [String: Data] {
        let files = ["Profiles/0D5A3C9E-7B21-4F6A-9C1E-2B8D4A6F1E01/Extensions/installed.json": Data("{\"ids\":[\"a\"]}".utf8),
                     "profile.json": Data("{\"identifier\":\"0D5A3C9E-7B21-4F6A-9C1E-2B8D4A6F1E01\"}".utf8)]
        for (path, data) in files {
            let url = target.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        return files
    }

    func expectRenamed(holding state: BrowserState, files: [String: Data] = [:]) throws {
        for era in Era.all { #expect(!exists(folder(era))) }
        #expect(names(folder).filter { $0.hasPrefix("crs.") || $0.hasPrefix("crest.") }.isEmpty, "\(names(folder))")
        #expect(!exists(folder.appending(path: "loom.sqlite-wal")), "the library is one file until the store opens it")
        for (path, data) in files { #expect(try Data(contentsOf: folder.appending(path: path)) == data, "\(path)") }
        let store = try LoonStore(url: folder.appending(path: "loom.sqlite"))
        defer { store.close() }
        #expect(store.state == state)
        #expect(try RawDatabase(folder.appending(path: "loom.sqlite")).scalar("PRAGMA application_id") == Int(Schema.applicationID))
        #expect(exists(folder.appending(path: "loom.sqlite-wal")), "the store writes ahead again")
    }

    @Test(arguments: Era.all)
    func movesTheDefaultFolderAndDatabaseKeepingLoggedChanges(era: Era) throws {
        let state = try seed(in: folder(era), as: era.database)
        let files = try seedProfileFiles(in: folder(era))
        try run()
        try expectRenamed(holding: state, files: files)
    }

    @Test(arguments: Era.all)
    func renamesTheDatabaseInAFolderThePersonChose(era: Era) throws {
        let state = try seed(in: folder, as: era.database)
        let files = try seedProfileFiles(in: folder)
        try run(defaultFolders: false)
        try expectRenamed(holding: state, files: files)
    }

    /// A Crest build stopped while it was moving a CRS library left `crs.sqlite` in the Crest folder.
    @Test func finishesACrestMoveThatStoppedBeforeTheDatabase() throws {
        let state = try seed(in: folder(.crest), as: Era.crs.database)
        try Data().write(to: folder(.crest).appending(path: "crs.sqlite.lock"))
        try run()
        try expectRenamed(holding: state)
    }

    /// A Crest build that quit normally left its lock file beside its database.
    @Test func removesTheLockFileAnEarlierStoreLeft() throws {
        let state = try seed(in: folder(.crest), as: Era.crest.database)
        try LoonStore(url: folder(.crest).appending(path: "crest.sqlite")).close()
        #expect(exists(folder(.crest).appending(path: "crest.sqlite.lock")))
        try run()
        #expect(names(folder) == ["loom.sqlite"])
        try expectRenamed(holding: state)
    }

    @Test(arguments: Era.all)
    func movesAnEarlierFolderThatHasNoDatabaseYet(era: Era) throws {
        let files = try seedProfileFiles(in: folder(era))
        try run()
        #expect(!exists(folder(era)))
        #expect(names(folder) == ["Profiles", "profile.json"], "no lock file is left behind")
        for (path, data) in files { #expect(try Data(contentsOf: folder.appending(path: path)) == data) }
    }

    @Test func doesNothingWithoutAnEarlierLibrary() throws {
        try run()
        #expect(!exists(folder), "the store creates the folder, not the rename")
        let state = try LoonStore(url: home.database).state
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: home.database, to: folder.appending(path: "loom.sqlite"))
        try run()
        let store = try LoonStore(url: folder.appending(path: "loom.sqlite"))
        #expect(store.state == state)
        store.close()
    }

    /// A stop after any step, as a crash or power loss there would leave it, keeps the library
    /// under one name with all its state, and the next launch finishes the move.
    @Test(arguments: Era.all, [LibraryRename.Step.movedFolder, .leftWAL, .movedDatabase, .removedLegacyLock])
    func aStopAfterAnyStepIsFinishedNextTime(era: Era, step: LibraryRename.Step) throws {
        let state = try seed(in: folder(era), as: era.database)
        let files = try seedProfileFiles(in: folder(era))
        expectError(.database(code: -1, message: "stopped")) { () throws(CoreError) in
            try run { $0 == step ? .database(code: -1, message: "stopped") : nil }
        }
        let databases = [folder(era).appending(path: era.database), folder.appending(path: era.database),
                         folder.appending(path: "loom.sqlite")].filter(exists)
        #expect(databases.count == 1, "one library, under one name: \(databases)")
        try run()
        try expectRenamed(holding: state, files: files)
    }

    // MARK: Refusals

    /// Runs the rename expecting a refusal naming `paths`, and checks nothing under `roots` changed.
    func expectRefused(naming paths: [URL], defaultFolders: Bool = true, roots: [URL]) throws {
        let before = try snapshot(roots)
        expectError(.conflictingLibraries(paths.map(path))) { () throws(CoreError) in try run(defaultFolders: defaultFolders) }
        #expect(try snapshot(roots) == before)
        #expect(try snapshot(roots).keys.allSatisfy { !$0.hasSuffix(".lock") }, "the refusal takes no locks")
    }

    @Test(arguments: Era.all)
    func refusesAnEarlierFolderBesideTheCurrentOne(era: Era) throws {
        try seed(in: folder(era), as: era.database)
        try seed(in: folder, as: "loom.sqlite", space: "Current")
        try expectRefused(naming: [folder(era), folder], roots: [folder(era), folder])
    }

    @Test func refusesLibrariesUnderBothEarlierFolderNames() throws {
        try seed(in: folder(.crest), as: Era.crest.database)
        try seed(in: folder(.crs), as: Era.crs.database, space: "Older")
        try expectRefused(naming: [folder(.crest), folder(.crs)], roots: [folder(.crest), folder(.crs)])
        #expect(!exists(folder))
    }

    @Test func refusesLibrariesUnderEveryFolderName() throws {
        try seed(in: folder(.crest), as: Era.crest.database)
        try seed(in: folder(.crs), as: Era.crs.database, space: "Older")
        try seed(in: folder, as: "loom.sqlite", space: "Current")
        try expectRefused(naming: [folder(.crest), folder(.crs), folder], roots: [folder(.crest), folder(.crs), folder])
    }

    @Test(arguments: Era.all)
    func refusesAnEarlierFileBesideTheCurrentOne(era: Era) throws {
        try seed(in: folder, as: era.database)
        let other = try TempDirectory()
        try LoonStore(url: other.database).close()
        try FileManager.default.copyItem(at: other.database, to: folder.appending(path: "loom.sqlite"))
        try expectRefused(naming: [folder.appending(path: era.database), folder.appending(path: "loom.sqlite")],
                          defaultFolders: false, roots: [folder])
    }

    /// The current name's log alone still holds committed changes, so it counts as a library.
    @Test func refusesAnEarlierFileBesideTheCurrentLog() throws {
        try seed(in: folder, as: Era.crest.database)
        try Data("log".utf8).write(to: folder.appending(path: "loom.sqlite-wal"))
        try expectRefused(naming: [folder.appending(path: "crest.sqlite"), folder.appending(path: "loom.sqlite-wal")],
                          defaultFolders: false, roots: [folder])
    }

    @Test func refusesBothEarlierFileNamesInOneFolder() throws {
        try seed(in: folder, as: Era.crest.database)
        try seed(in: folder, as: Era.crs.database, space: "Older")
        try expectRefused(naming: [folder.appending(path: "crest.sqlite"), folder.appending(path: "crs.sqlite")],
                          defaultFolders: false, roots: [folder])
    }

    /// The same files in an earlier default folder are refused before the folder moves.
    @Test func refusesBothEarlierFileNamesInAnEarlierFolder() throws {
        try seed(in: folder(.crest), as: Era.crest.database)
        try seed(in: folder(.crest), as: Era.crs.database, space: "Older")
        try expectRefused(naming: [folder(.crest).appending(path: "crest.sqlite"), folder(.crest).appending(path: "crs.sqlite")],
                          roots: [folder(.crest)])
        #expect(!exists(folder))
    }

    @Test(arguments: Era.all)
    func waitsForAnotherCopyUsingTheEarlierLibrary(era: Era) throws {
        let state = try seed(in: folder(era), as: era.database)
        let open = try LoonStore(url: folder(era).appending(path: era.database))
        expectError(.storeLocked) { () throws(CoreError) in try run() }
        #expect(exists(folder(era).appending(path: era.database)))
        #expect(!exists(folder))
        open.close()
        try run()
        try expectRenamed(holding: state)
    }

    /// A Crest build moving a CRS library holds `crs.sqlite.lock` in the Crest folder.
    @Test func waitsForACrestBuildFinishingItsOwnMove() throws {
        let state = try seed(in: folder(.crest), as: Era.crs.database)
        let held = try FileLock(path: path(folder(.crest).appending(path: "crs.sqlite.lock")))
        expectError(.storeLocked) { () throws(CoreError) in try run() }
        #expect(!exists(folder))
        held.release()
        try run()
        try expectRenamed(holding: state)
    }

    @Test(arguments: Era.all)
    func leavesAForeignFileUnderAnEarlierNameUntouched(era: Era) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let foreign = folder.appending(path: era.database)
        try RawDatabase(foreign).execute("CREATE TABLE bookmarks (url TEXT); INSERT INTO bookmarks VALUES ('https://example.test')")
        let bytes = try fileBytes(foreign)
        expectError(.notALoonDatabase) { () throws(CoreError) in try run(defaultFolders: false) }
        #expect(try fileBytes(foreign) == bytes)
        #expect(!exists(folder.appending(path: "loom.sqlite")))
    }

    // MARK: Helpers

    func path(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Every file under `roots`, by path, with its bytes.
    func snapshot(_ roots: [URL]) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for root in roots {
            let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
            while let url = enumerator?.nextObject() as? URL {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                files[url.path(percentEncoded: false)] = try Data(contentsOf: url)
            }
        }
        return files
    }
}
