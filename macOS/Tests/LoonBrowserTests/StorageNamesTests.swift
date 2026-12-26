// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Loon saves its data under its own names, and moves a library or window frame saved under an earlier name
/// (Loom, before it Crest, and before that CRS), and what its earlier bundle identifier names, to them without
/// losing anything.
@MainActor
final class StorageNamesTests: XCTestCase {
    var home: URL!
    func folder(_ era: StorageNames.Legacy) -> URL { home.appending(path: era.libraryFolder, directoryHint: .isDirectory) }
    var folder: URL { home.appending(path: StorageNames.libraryFolder, directoryHint: .isDirectory) }

    override func setUp() async throws {
        // `NSApp`, which a launch reads, is nil until something asks for the shared application.
        NSApplication.shared.setActivationPolicy(.prohibited)
        home = FileManager.default.temporaryDirectory.appending(path: "loon-home-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home.appending(path: "Library/Application Support"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: home)
    }

    /// Plan for renaming Crescent to Loon: the library folder, database and window frames are named Loon, and so is
    /// the app's bundle identifier.
    func testStorageNamesAreLoon() throws {
        let node = NodeID()
        let names = [StorageNames.libraryFolder, StorageNames.database, StorageNames.browserWindowFrame,
                     StorageNames.webAppWindowFrame(node)]
        XCTAssertEqual(names, ["Library/Application Support/Loon", "loon.sqlite", "LoonBrowserWindow",
                               "LoonApp-\(node.rawValue.uuidString)"])
        XCTAssertEqual(try DefaultBrowserTests.packagedInfo()["CFBundleIdentifier"] as? String, StorageNames.bundleIdentifier)
        XCTAssertEqual(StorageNames.bundleIdentifier, "io.github.picturesuo.loon")
    }

    func testEarlierNamesAreLoomThenCrestThenCRS() {
        let node = NodeID()
        XCTAssertEqual(StorageNames.Legacy.all.map(\.libraryFolder),
                       ["Library/Application Support/Loom", "Library/Application Support/Crest", "Library/Application Support/CRS"])
        XCTAssertEqual(StorageNames.Legacy.all.map(\.database), ["loom.sqlite", "crest.sqlite", "crs.sqlite"])
        XCTAssertEqual(StorageNames.Legacy.all.map(\.browserWindowFrame), ["LoomBrowserWindow", "CrestBrowserWindow", "CRSBrowserWindow"])
        XCTAssertEqual(StorageNames.Legacy.all.map { $0.webAppWindowFrame(node) },
                       ["LoomApp-\(node.rawValue.uuidString)", "CrestApp-\(node.rawValue.uuidString)", "CRSApp-\(node.rawValue.uuidString)"])
    }

    /// The app's own identifier, and a copy named after it, have the earlier identifier; no other program does, so a
    /// test runner never moves the app's data.
    func testTheEarlierIdentifierIsTheAppsOwnBeforeTheRename() {
        XCTAssertEqual(StorageNames.earlierIdentifier(of: "io.github.picturesuo.loon"), "io.github.picturesuo.crs")
        XCTAssertEqual(StorageNames.earlierIdentifier(of: "IO.github.picturesuo.Loon"), "io.github.picturesuo.crs")
        XCTAssertEqual(StorageNames.earlierIdentifier(of: "io.github.picturesuo.loon.check-1f2e"), "io.github.picturesuo.crs.check-1f2e")
        XCTAssertNil(StorageNames.earlierIdentifier(of: "io.github.picturesuo.loonish"))
        // Loon Living (Living/) keeps its own data; Loon must never take it for its own.
        XCTAssertNil(StorageNames.earlierIdentifier(of: "io.github.picturesuo.loon-living"))
        XCTAssertNil(StorageNames.earlierIdentifier(of: "com.apple.dt.xctest.tool"))
        XCTAssertNil(StorageNames.earlierIdentifier(of: nil))
    }

    /// Preferences stay under the account's own home whatever home a process is given, so the app's own identifier
    /// moves only in the account's home, while a copy under an identifier of its own moves in any home.
    func testALaunchMovesTheAppsOwnIdentifierOnlyInTheAccountsHome() throws {
        let own = LaunchOptions.defaults(home: home, bundleIdentifier: "io.github.picturesuo.loon", accountHome: home)
        XCTAssertEqual(own.identifierMove, IdentifierMove(earlier: "io.github.picturesuo.crs", current: "io.github.picturesuo.loon",
                                                          library: home.appending(path: "Library", directoryHint: .isDirectory)))
        let elsewhere = LaunchOptions.defaults(home: home, bundleIdentifier: "io.github.picturesuo.loon",
                                               accountHome: URL(filePath: "/Users/someone", directoryHint: .isDirectory))
        XCTAssertNil(elsewhere.identifierMove)
        let copy = LaunchOptions.defaults(home: home, bundleIdentifier: "io.github.picturesuo.loon.check-1f2e",
                                          accountHome: URL(filePath: "/Users/someone", directoryHint: .isDirectory))
        XCTAssertEqual(copy.identifierMove?.earlier, "io.github.picturesuo.crs.check-1f2e")
        XCTAssertNil(LaunchOptions.defaults(home: home).identifierMove, "the test runner has no earlier identifier")
    }

    func testDefaultLaunchMovesTheEarlierFoldersAndAChosenFolderOnlyItsFiles() throws {
        let options = try LaunchOptions.parse([], defaults: .defaults(home: home))
        XCTAssertEqual(options.dataDirectory, folder)
        XCTAssertEqual(options.earlierLibraries, [LibraryRename.Era(directory: folder(.loom), database: "loom.sqlite"),
                                                  LibraryRename.Era(directory: folder(.crest), database: "crest.sqlite"),
                                                  LibraryRename.Era(directory: folder(.crs), database: "crs.sqlite")])
        let chosen = try LaunchOptions.parse(["--data-dir", home.appending(path: "Elsewhere").path()], defaults: .defaults(home: home))
        XCTAssertEqual(chosen.earlierLibraries, [LibraryRename.Era(directory: nil, database: "loom.sqlite"),
                                                 LibraryRename.Era(directory: nil, database: "crest.sqlite"),
                                                 LibraryRename.Era(directory: nil, database: "crs.sqlite")])
        // The default folder named outright is the default library, so a check can run the launch's own move.
        let named = try LaunchOptions.parse(["--data-dir", folder.path(percentEncoded: false) + "/"], defaults: .defaults(home: home))
        XCTAssertEqual(named.earlierLibraries, options.earlierLibraries)
    }

    /// An installed Loom library opens under ~/Library/Application Support/Loon, and nothing stays under Loom.
    func testTheLoomLibraryOpensUnderLoonWithoutAnotherFolder() throws {
        let installed = folder(.loom)
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        let store = try LoonStore(url: installed.appending(path: "loom.sqlite"))
        try store.perform(.renameSpace(store.state.selectedSpaceID, name: "Fen"))
        let saved = store.state
        store.close()
        let options = try LaunchOptions.parse([], defaults: .defaults(home: home))
        let app = try BrowserApplication(dataDirectory: options.dataDirectory, earlierLibraries: options.earlierLibraries,
                                         downloadsDirectory: home.appending(path: "Downloads"), hidden: true,
                                         persistsExtensionStorage: false)
        defer { app.shutDown() }
        XCTAssertEqual(app.state, saved)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path(percentEncoded: false)), ["Loon"])
        XCTAssertThrowsError(try LoonStore(url: folder.appending(path: "loon.sqlite")), "the launch holds the moved library")
    }

    /// Once started, a launch writes the day's copy of the library to `Backups/loon-daily-<UTC date>.sqlite` beside
    /// `loon.sqlite` on a background task, once a day; a library the launch created gets none.
    func testALaunchCopiesTheLibraryBesideItOnceADay() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try LoonStore(url: folder.appending(path: StorageNames.database))
        try store.perform(.renameSpace(store.state.selectedSpaceID, name: "Fen"))
        store.close()
        let options = try LaunchOptions.parse([], defaults: .defaults(home: home))
        let browser = try BrowserApplication(dataDirectory: options.dataDirectory, earlierLibraries: options.earlierLibraries,
                                             downloadsDirectory: home.appending(path: "Downloads"), hidden: true,
                                             persistsExtensionStorage: false)
        browser.startDailyBackups()
        let started = try XCTUnwrap(browser.dailyBackup)
        let written = try await started.task.value
        let copy = try XCTUnwrap(written)
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.timeZone = TimeZone(identifier: "UTC")
        utc.dateFormat = "yyyy-MM-dd"
        XCTAssertEqual(copy.path(percentEncoded: false),
                       folder.appending(path: "Backups/loon-daily-\(utc.string(from: started.daily.date)).sqlite").path(percentEncoded: false))
        browser.startDailyBackups()
        XCTAssertEqual(browser.dailyBackup?.task, started.task, "the same day starts no other copy")
        let state = browser.state
        browser.shutDown()
        let restored = home.appending(path: "Restored", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: restored, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: copy, to: restored.appending(path: StorageNames.database))
        let reopened = try LoonStore(url: restored.appending(path: StorageNames.database))
        XCTAssertEqual(reopened.state, state, "the copy holds the library")
        reopened.close()

        let fresh = home.appending(path: "Fresh", directoryHint: .isDirectory)
        let created = try BrowserApplication(dataDirectory: fresh, downloadsDirectory: home.appending(path: "Downloads"),
                                             hidden: true, persistsExtensionStorage: false)
        created.startDailyBackups()
        XCTAssertNil(created.dailyBackup)
        created.shutDown()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.appending(path: "Backups").path(percentEncoded: false)))
    }

    /// A library left in an earlier default folder opens as the same profiles, spaces, tabs and
    /// settings from `~/Library/Application Support/Loon/loon.sqlite`, with each profile's
    /// extension folder beside it.
    func testLaunchMovesTheEarlierDefaultLibraries() throws {
        for era in StorageNames.Legacy.all {
            try FileManager.default.createDirectory(at: folder(era), withIntermediateDirectories: true)
            let store = try LoonStore(url: folder(era).appending(path: era.database))
            let space = store.state.selectedSpaceID, profile = store.state.selectedProfile.id
            try store.perform([.renameSpace(space, name: "Studio"), .createFolder(title: "Projects", at: Location(.kept(profile))),
                               .openTab(url: URL(string: "https://example.test/kept")!, title: "Kept", at: Location(.kept(profile))),
                               .setSidebarWidth(300), .setCompactSidebar(true)])
            let saved = store.state
            store.close()
            let installed = folder(era).appending(path: "Profiles/\(profile.rawValue.uuidString)/Extensions/installed.json")
            try FileManager.default.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{\"ids\":[\"a\"]}".utf8).write(to: installed)

            let options = try LaunchOptions.parse([], defaults: .defaults(home: home))
            let browser = try BrowserApplication(dataDirectory: options.dataDirectory, earlierLibraries: options.earlierLibraries,
                                                 downloadsDirectory: home.appending(path: "Downloads"), hidden: true,
                                                 persistsExtensionStorage: false)
            XCTAssertEqual(browser.state, saved, era.libraryFolder)
            XCTAssertEqual(browser.profileDirectory(profile).appending(path: "Extensions/installed.json").path(),
                           folder.appending(path: "Profiles/\(profile.rawValue.uuidString)/Extensions/installed.json").path())
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Profiles/\(profile.rawValue.uuidString)/Extensions/installed.json")),
                           Data("{\"ids\":[\"a\"]}".utf8))
            browser.shutDown()
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder(era).path(percentEncoded: false)))
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            XCTAssertTrue(names.contains(StorageNames.database))
            XCTAssertEqual(names.filter { $0.hasPrefix("crs.") || $0.hasPrefix("crest.") || $0.hasPrefix("loom.") }, [])
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// Libraries under more than one folder name are refused with every path named, and none is changed.
    func testLaunchRefusesLibrariesUnderMoreThanOneName() throws {
        let crest = (folder(.crest), StorageNames.Legacy.crest.database), crs = (folder(.crs), StorageNames.Legacy.crs.database)
        let loom = (folder(.loom), StorageNames.Legacy.loom.database), loon = (folder, StorageNames.database)
        for libraries in [[loom, loon], [crs, loon], [crest, loon], [loom, crest], [crest, crs], [loom, crest, crs, loon]] {
            for (directory, name) in libraries {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try LoonStore(url: directory.appending(path: name)).close()
            }
            let files = libraries.map { $0.0.appending(path: $0.1) }
            let bytes = try files.map { try Data(contentsOf: $0) }
            let options = try LaunchOptions.parse([], defaults: .defaults(home: home))
            XCTAssertThrowsError(try BrowserApplication(dataDirectory: options.dataDirectory, earlierLibraries: options.earlierLibraries,
                                                        downloadsDirectory: home.appending(path: "Downloads"), hidden: true)) { error in
                let message = BrowserApplication.describe(error, context: .open)
                for (directory, _) in libraries {
                    XCTAssertTrue(message.contains(directory.path(percentEncoded: false).dropLast()), message)
                }
            }
            XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, bytes)
            for (directory, _) in libraries { try FileManager.default.removeItem(at: directory) }
        }
    }

    /// A window saved under one of its earlier frame names opens where it was and is saved under its new name.
    func testWindowTakesOverItsEarlierSavedFrame() {
        let suffix = UUID().uuidString
        let older = "CRSTestWindow-\(suffix)", newer = "CrestTestWindow-\(suffix)", current = "LoonTestWindow-\(suffix)"
        let legacy = [newer, older]
        defer { (legacy + [current]).forEach { NSWindow.removeFrame(usingName: $0) } }
        func makeWindow() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled, .resizable],
                                  backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window
        }
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let placed = NSRect(x: visible.minX + 40, y: visible.minY + 60, width: 640, height: 480)
        let old = makeWindow()

        for name in legacy {
            old.setFrame(placed, display: false)
            old.saveFrame(usingName: name)
            let window = makeWindow()
            window.setFrameAutosaveName(current, replacing: legacy)
            XCTAssertEqual(window.frame, placed, name)
            XCTAssertEqual(window.frameAutosaveName, current)
            XCTAssertFalse(makeWindow().setFrameUsingName(name), "the earlier name is forgotten")
            let reopened = makeWindow()
            XCTAssertTrue(reopened.setFrameUsingName(current))
            XCTAssertEqual(reopened.frame, placed)
            window.setFrameAutosaveName("")
            NSWindow.removeFrame(usingName: current)
        }

        // The newer earlier name wins over the older one, and both are forgotten.
        old.setFrame(placed, display: false)
        old.saveFrame(usingName: newer)
        old.setFrame(placed.offsetBy(dx: 30, dy: 30), display: false)
        old.saveFrame(usingName: older)
        let both = makeWindow()
        both.setFrameAutosaveName(current, replacing: legacy)
        XCTAssertEqual(both.frame, placed)
        XCTAssertFalse(legacy.contains { makeWindow().setFrameUsingName($0) })
        both.setFrameAutosaveName("")

        // A frame already saved under the new name wins over a leftover earlier one.
        old.setFrame(placed.offsetBy(dx: 20, dy: 20), display: false)
        old.saveFrame(usingName: older)
        let next = makeWindow()
        next.setFrameAutosaveName(current, replacing: legacy)
        XCTAssertEqual(next.frame, placed)
        next.setFrameAutosaveName("")
    }
}
