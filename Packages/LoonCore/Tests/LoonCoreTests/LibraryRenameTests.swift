// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// A library saved under one of Loon's earlier names (folder `Loom` with `loom.sqlite`, before that
/// folder `Crest` with `crest.sqlite`, and before that folder `CRS` with `crs.sqlite`) is moved to the current ones before the store
/// opens it, keeping every byte of its state; libraries under more than one name, or one another
/// copy is using, are refused with nothing moved.
@MainActor
@Suite struct LibraryRenameTests {
    /// One earlier set of names, as `StorageNames.Legacy` in the shell lists them.
    struct Era: Sendable, CustomTestStringConvertible {
        var folder: String
        var database: String
        var testDescription: String { folder }

        static let loom = Era(folder: "Loom", database: "loom.sqlite")
        static let crest = Era(folder: "Crest", database: "crest.sqlite")
        static let crs = Era(folder: "CRS", database: "crs.sqlite")
        /// Newest first, as the shell passes them.
        static let all = [loom, crest, crs]
    }

    let home: TempDirectory
    var folder: URL { home.url.appending(path: "Loon", directoryHint: .isDirectory) }
    func folder(_ era: Era) -> URL { home.url.appending(path: era.folder, directoryHint: .isDirectory) }

    init() throws { home = try TempDirectory() }

    func run(defaultFolders: Bool = true, whileLocked: (() throws(CoreError) -> Void)? = nil,
             afterStep: ((LibraryRename.Step) -> CoreError?)? = nil) throws(CoreError) {
        let earlier = Era.all.map { LibraryRename.Era(directory: defaultFolders ? folder($0) : nil, database: $0.database) }
        try LibraryRename.run(directory: folder, database: "loon.sqlite", earlier: earlier, whileLocked: whileLocked,
                              afterStep: afterStep)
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
        try store.openTab("kept", in: .kept(store.profile), parent: folderID)
        try store.perform(.renameSpace(store.space, name: space))
        try store.openTab("temporary")
        let state = store.state
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            try FileManager.default.copyItem(at: scratch.url.appending(path: "loon.sqlite\(suffix)"),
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
        #expect(names(folder).filter { $0.hasPrefix("crs.") || $0.hasPrefix("crest.") || $0.hasPrefix("loom.") }.isEmpty, "\(names(folder))")
        #expect(!exists(folder.appending(path: "loon.sqlite-wal")), "the library is one file until the store opens it")
        for (path, data) in files { #expect(try Data(contentsOf: folder.appending(path: path)) == data, "\(path)") }
        let store = try LoonStore(url: folder.appending(path: "loon.sqlite"))
        defer { store.close() }
        #expect(store.state == state)
        #expect(try RawDatabase(folder.appending(path: "loon.sqlite")).scalar("PRAGMA application_id") == Int(Schema.applicationID))
        #expect(exists(folder.appending(path: "loon.sqlite-wal")), "the store writes ahead again")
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
        #expect(names(folder) == ["loon.sqlite"])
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
        try FileManager.default.moveItem(at: home.database, to: folder.appending(path: "loon.sqlite"))
        try run()
        let store = try LoonStore(url: folder.appending(path: "loon.sqlite"))
        #expect(store.state == state)
        store.close()
    }

    /// A stop after any step, as a crash or power loss there would leave it, keeps the library
    /// under one name with all its state, and the next launch finishes the move.
    @Test(arguments: Era.all, [LibraryRename.Step.movedFolder, .leftWAL, .movedDatabase, .movedBackup, .removedLegacyLock])
    func aStopAfterAnyStepIsFinishedNextTime(era: Era, step: LibraryRename.Step) throws {
        let state = try seed(in: folder(era), as: era.database)
        let files = try seedProfileFiles(in: folder(era))
        let copies = try seedBackups(in: folder(era), stem: era.database.replacingOccurrences(of: ".sqlite", with: ""))
        expectError(.database(code: -1, message: "stopped")) { () throws(CoreError) in
            try run(afterStep: { $0 == step ? .database(code: -1, message: "stopped") : nil })
        }
        let databases = [folder(era).appending(path: era.database), folder.appending(path: era.database),
                         folder.appending(path: "loon.sqlite")].filter(exists)
        #expect(databases.count == 1, "one library, under one name: \(databases)")
        try run()
        try expectRenamed(holding: state, files: files)
        try expectBackupsRenamed(copies)
    }

    // MARK: Backups

    /// Copies `LibraryBackup` made of an earlier library, by the names it gives them, plus a file it does not name.
    /// Returns each copy's bytes by its name under the current stem `loon`.
    func seedBackups(in target: URL, stem: String) throws -> [String: Data] {
        let backups = target.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        var renamed: [String: Data] = [:]
        for (index, suffix) in ["-daily-2026-12-08.sqlite", "-daily-2026-12-09.sqlite", "-v2-20261209T141502Z.sqlite"].enumerated() {
            let bytes = Data("copy \(index)".utf8)
            try bytes.write(to: backups.appending(path: stem + suffix))
            renamed["loon" + suffix] = bytes
        }
        try Data("notes".utf8).write(to: backups.appending(path: "\(stem)-notes.txt"))
        return renamed
    }

    func expectBackupsRenamed(_ copies: [String: Data], others: [String] = []) throws {
        let backups = folder.appending(path: "Backups")
        let found = names(backups)
        for (name, bytes) in copies { #expect(try Data(contentsOf: backups.appending(path: name)) == bytes, "\(name)") }
        let stems = Era.all.map { $0.database.replacingOccurrences(of: ".sqlite", with: "") }
        let leftover = found.filter { name in stems.contains { name.hasPrefix($0 + "-") } && !name.hasSuffix("-notes.txt") }
        #expect(leftover.isEmpty, "no copy keeps an earlier name: \(found)")
        #expect(found.count == copies.count + 1, "the file LibraryBackup did not make is left as it is: \(found)")
    }

    /// Plan part 1 (rename the library to Loon): copies in Backups named after the Loom library take the Loon name.
    @Test(arguments: Era.all)
    func renamesTheBackupCopiesOfAMovedLibrary(era: Era) throws {
        let state = try seed(in: folder(era), as: era.database)
        let copies = try seedBackups(in: folder(era), stem: era.database.replacingOccurrences(of: ".sqlite", with: ""))
        try run()
        try expectRenamed(holding: state)
        try expectBackupsRenamed(copies)
    }

    /// A copy whose Loon name is already taken refuses the move of the copies, naming both, and renames none.
    @Test func refusesABackupCopyUnderBothNames() throws {
        let state = try seed(in: folder(.loom), as: Era.loom.database)
        _ = try seedBackups(in: folder(.loom), stem: "loom")
        // Stopped once the library moved, before its copies: they are still under the Loom name.
        expectError(.database(code: -1, message: "stopped")) { () throws(CoreError) in
            try run(afterStep: { $0 == .movedDatabase ? .database(code: -1, message: "stopped") : nil })
        }
        let backups = folder.appending(path: "Backups")
        try Data("other".utf8).write(to: backups.appending(path: "loon-daily-2026-12-09.sqlite"))
        let before = try snapshot([folder])
        expectError(.conflictingLibraries([path(backups.appending(path: "loom-daily-2026-12-09.sqlite")),
                                           path(backups.appending(path: "loon-daily-2026-12-09.sqlite"))])) {
            () throws(CoreError) in try run()
        }
        #expect(try snapshot([folder]) == before)
        let store = try LoonStore(url: folder.appending(path: "loon.sqlite"))
        #expect(store.state == state)
        store.close()
    }

    // MARK: While locked

    /// The shell moves the app's earlier bundle identifier's data while the library's locks are held and before
    /// anything is renamed; an earlier build holding its library keeps that from starting.
    @Test(arguments: Era.all)
    func runsTheLockedStepBeforeMovingAndUnderTheEarlierLock(era: Era) throws {
        let state = try seed(in: folder(era), as: era.database)
        var ran = 0
        try run(whileLocked: { () throws(CoreError) in
            ran += 1
            #expect(exists(folder(era).appending(path: era.database)), "nothing has moved yet")
            expectError(.storeLocked) { () throws(CoreError) in
                try FileLock(path: path(folder(era).appending(path: "\(era.database).lock")))
            }
        })
        #expect(ran == 1)
        try expectRenamed(holding: state)
    }

    /// With the library already under the current name, the step runs under the current library's lock, which is
    /// let go before the store opens.
    @Test func runsTheLockedStepUnderTheCurrentLock() throws {
        try seed(in: folder, as: "loon.sqlite")
        var ran = false
        try run(whileLocked: { () throws(CoreError) in
            ran = true
            expectError(.storeLocked) { () throws(CoreError) in
                try FileLock(path: path(folder.appending(path: "loon.sqlite.lock")))
            }
        })
        #expect(ran)
        try LoonStore(url: folder.appending(path: "loon.sqlite")).close()
    }

    @Test func aRunningCopyOfTheCurrentLibraryKeepsTheLockedStepFromStarting() throws {
        try seed(in: folder, as: "loon.sqlite")
        let open = try LoonStore(url: folder.appending(path: "loon.sqlite"))
        defer { open.close() }
        var ran = false
        expectError(.storeLocked) { () throws(CoreError) in try run(whileLocked: { () throws(CoreError) in ran = true }) }
        #expect(!ran)
    }

    @Test(arguments: Era.all)
    func aFailedLockedStepMovesNothing(era: Era) throws {
        try seed(in: folder(era), as: era.database)
        let before = try snapshot([folder(era)])
        expectError(.storeLocked) { () throws(CoreError) in try run(whileLocked: { () throws(CoreError) in throw .storeLocked }) }
        #expect(!exists(folder))
        #expect(try snapshot([folder(era)]).filter { !$0.key.hasSuffix(".lock") } == before)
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
        try seed(in: folder, as: "loon.sqlite", space: "Current")
        try expectRefused(naming: [folder(era), folder], roots: [folder(era), folder])
    }

    @Test func refusesLibrariesUnderTwoEarlierFolderNames() throws {
        try seed(in: folder(.crest), as: Era.crest.database)
        try seed(in: folder(.crs), as: Era.crs.database, space: "Older")
        try expectRefused(naming: [folder(.crest), folder(.crs)], roots: [folder(.crest), folder(.crs)])
        #expect(!exists(folder))
    }

    @Test func refusesLibrariesUnderEveryFolderName() throws {
        try seed(in: folder(.loom), as: Era.loom.database, space: "Newest")
        try seed(in: folder(.crest), as: Era.crest.database)
        try seed(in: folder(.crs), as: Era.crs.database, space: "Older")
        try seed(in: folder, as: "loon.sqlite", space: "Current")
        try expectRefused(naming: [folder(.loom), folder(.crest), folder(.crs), folder],
                          roots: [folder(.loom), folder(.crest), folder(.crs), folder])
    }

    @Test(arguments: Era.all)
    func refusesAnEarlierFileBesideTheCurrentOne(era: Era) throws {
        try seed(in: folder, as: era.database)
        let other = try TempDirectory()
        try LoonStore(url: other.database).close()
        try FileManager.default.copyItem(at: other.database, to: folder.appending(path: "loon.sqlite"))
        try expectRefused(naming: [folder.appending(path: era.database), folder.appending(path: "loon.sqlite")],
                          defaultFolders: false, roots: [folder])
    }

    /// The current name's log alone still holds committed changes, so it counts as a library.
    @Test func refusesAnEarlierFileBesideTheCurrentLog() throws {
        try seed(in: folder, as: Era.crest.database)
        try Data("log".utf8).write(to: folder.appending(path: "loon.sqlite-wal"))
        try expectRefused(naming: [folder.appending(path: "crest.sqlite"), folder.appending(path: "loon.sqlite-wal")],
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
        #expect(!exists(folder.appending(path: "loon.sqlite")))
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
