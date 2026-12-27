// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
@testable import LoonCore
import LoonRuntime
import XCTest
@testable import LoonBrowser

/// Plan for renaming Crescent to Loon, part 1: "Prove it in PackagedAppTests: everything an old-identifier build
/// wrote appears in the renamed build. That covers the library, a WebKit cookie and site storage, extension
/// storage, a Chromium profile's cookie and window frames. A stop after each step must finish on relaunch."
///
/// Two ad hoc signed copies of the packaged app stand in for the builds before and after the rename, under
/// identifiers of their own named after Loon's (`io.github.picturesuo.crs.check-<uuid>` and
/// `io.github.picturesuo.loon.check-<uuid>`), so nothing here reads or moves the everyday app's website data or
/// preferences. They run in scripts/test.sh's disposable home, whose default library folder they use as the app
/// does. The earlier copy is this build, so after it ran the test gives its library, backup copy and window frame
/// the names a Loom build gave them and saves a window frame and an App Icon choice, which a hidden run never does.
extension PackagedAppTests {
    /// What the earlier copy left, and where; `stash` keeps a copy of it to start each round from.
    struct EarlierBuild {
        var home: URL
        var earlier: String
        var current: String
        var oldApp: URL
        var newApp: URL
        var webKitProfile: String
        var chromiumProfile: String
        var frame: String
        /// The most visits the extension had counted when the earlier copy last showed it a page.
        var earlierVisits = 0
        var stash: URL

        var support: URL { home.appending(path: "Library/Application Support", directoryHint: .isDirectory) }
        var loom: URL { support.appending(path: "Loom", directoryHint: .isDirectory) }
        var loon: URL { support.appending(path: "Loon", directoryHint: .isDirectory) }
        var library: URL { home.appending(path: "Library", directoryHint: .isDirectory) }
        var move: IdentifierMove { IdentifierMove(earlier: earlier, current: current, library: library) }
        /// Everything an identifier names, under the home's Library, by its path there.
        func identifierFolders(_ identifier: String) -> [String] {
            ["WebKit/\(identifier)", "HTTPStorages/\(identifier)", "Caches/\(identifier)",
             "Saved Application State/\(identifier).savedState"]
        }
    }

    /// The disposable home scripts/test.sh gives this run, or a skip.
    func disposableHome() throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        // scripts/test.sh's home path can hold a double slash (TMPDIR ends in one), which the home folder drops.
        guard let fixed = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              URL(filePath: fixed).standardizedFileURL.path == home.standardizedFileURL.path,
              home.standardizedFileURL.path != IdentifierMove.accountHome?.standardizedFileURL.path else {
            throw XCTSkip("run through scripts/test.sh, which gives the test a disposable home")
        }
        return home
    }

    /// A copy of the app under `identifier`, claiming no web links, signed ad hoc, as scripts/background-check.sh
    /// makes one.
    func copyApp(_ appPath: String, identifier: String, into folder: URL) throws -> URL {
        let app = folder.appending(path: "\(identifier)/Loon.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
        try tool("/usr/bin/ditto", [appPath, app.path(percentEncoded: false)])
        let plist = app.appending(path: "Contents/Info.plist").path(percentEncoded: false)
        try tool("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleIdentifier \(identifier)", plist])
        for key in ["CFBundleURLTypes", "CFBundleDocumentTypes"] {
            try tool("/usr/libexec/PlistBuddy", ["-c", "Delete :\(key)", plist])
        }
        try tool("/usr/bin/codesign", ["--force", "--sign", "-", app.path(percentEncoded: false)])
        XCTAssertEqual(Bundle(url: app)?.bundleIdentifier, identifier)
        return app
    }

    @discardableResult
    func tool(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(path) \(arguments): \(output)")
        return output
    }

    /// Runs the earlier copy twice on the default library folder under the Loom name: a WebKit profile stores a
    /// cookie and site storage on a fixture page while an extension counts its visits, then a Chromium profile
    /// stores a lasting cookie. Then the library and window frame take their Loom names and the result is stashed.
    func runEarlierBuild(_ appPath: String, server: FixtureServer, work: URL) throws -> EarlierBuild {
        let home = try disposableHome()
        let suffix = "check-\(UUID().uuidString.lowercased())"
        var build = EarlierBuild(home: home, earlier: "\(StorageNames.earlierBundleIdentifier).\(suffix)",
                                 current: "\(StorageNames.bundleIdentifier).\(suffix)", oldApp: work, newApp: work,
                                 webKitProfile: "", chromiumProfile: "", frame: "", stash: work.appending(path: "stash"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: build.loom.path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: build.loon.path(percentEncoded: false)))
        build.oldApp = try copyApp(appPath, identifier: build.earlier, into: work)
        build.newApp = try copyApp(appPath, identifier: build.current, into: work)
        return build
    }

    func cleanUp(_ build: EarlierBuild) {
        let preferences = SystemPreferenceDomains()
        [build.earlier, build.current].forEach(preferences.removeDomain)
        for folder in build.identifierFolders(build.earlier) + build.identifierFolders(build.current) {
            try? FileManager.default.removeItem(at: build.library.appending(path: folder))
        }
        try? FileManager.default.removeItem(at: build.loom)
        try? FileManager.default.removeItem(at: build.loon)
    }

    /// The two runs of the earlier copy, then the Loom names; see `runEarlierBuild`.
    func seedEarlierBuild(_ build: inout EarlierBuild, server: FixtureServer, work: URL) async throws {
        let messenger = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../Packages/LoonExtensions/Tests/LoonExtensionsTests/Fixtures/messenger").standardizedFileURL
        let oldApp = build.oldApp.path(percentEncoded: false)
        let first = try await runPackaged(oldApp, data: build.loom, receipt: work.appending(path: "old-webkit.json"),
                                          extra: ["--check-extension", messenger.path(percentEncoded: false)],
                                          urls: [server.url("/site-data?v=kept"), server.url("/page/one"), server.url("/page/two")])
        XCTAssertEqual(first.status, 0, "\(first.receipt)")
        build.webKitProfile = try XCTUnwrap(first.receipt["profileIdentifier"] as? String)
        let shown = first.receipt["tabs"] as? [[String: Any]] ?? []
        XCTAssertEqual(shown.first?["title"] as? String, "Stored kept", "the page stored its cookie and site storage")
        // A reply can still be on its way when the receipt is written, so the count is the most any page showed.
        build.earlierVisits = try XCTUnwrap(shown.compactMap { visits(in: $0) }.max(), "the extension counted a visit: \(shown)")

        let database = build.loom.appending(path: StorageNames.database)
        let store = try LoonStore(url: database)
        let chromium = ProfileID()
        try store.perform([.createProfile(id: chromium, name: "Chromium", engine: .chromium), .selectProfile(chromium)])
        store.close()
        build.chromiumProfile = chromium.description
        let second = try await runPackaged(oldApp, data: build.loom, receipt: work.appending(path: "old-chromium.json"),
                                           urls: [server.url("/site-data?v=chromium")])
        XCTAssertEqual(second.status, 0, "\(second.receipt)")
        XCTAssertEqual(second.receipt["profileIdentifier"] as? String, build.chromiumProfile)
        // The cookie comes with the page; the title changes only once the page's script has stored the rest.
        XCTAssertTrue(((second.receipt["tabs"] as? [[String: Any]])?.first?["title"] as? String ?? "").hasPrefix("Stor"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: build.loom.appending(path: "Chromium/\(chromium.rawValue.uuidString)")
            .path(percentEncoded: false)), "the Chromium profile keeps its data in the library's folder")

        // The names a build from before the rename gave the library, its copies and the window's frame.
        let fm = FileManager.default
        for suffix in ["", "-wal", "-shm", ".lock"] where fm.fileExists(atPath: database.path(percentEncoded: false) + suffix) {
            try fm.moveItem(atPath: database.path(percentEncoded: false) + suffix,
                            toPath: build.loom.appending(path: StorageNames.Legacy.loom.database).path(percentEncoded: false) + suffix)
        }
        let backups = build.loom.appending(path: "Backups", directoryHint: .isDirectory)
        try fm.createDirectory(at: backups, withIntermediateDirectories: true)
        try fm.copyItem(at: build.loom.appending(path: StorageNames.Legacy.loom.database),
                        to: backups.appending(path: "loom-daily-2026-12-09.sqlite"))
        let preferences = SystemPreferenceDomains()
        // A hidden run saves no window frame or App Icon choice, so they are written as a Loom build left them.
        var values = preferences.domain(build.earlier) ?? [:]
        build.frame = "40 60 1200 800 0 0 1512 949 "
        values["NSWindow Frame \(StorageNames.Legacy.loom.browserWindowFrame)"] = build.frame
        values[AppIcon.Choice.key] = "stargazer"
        preferences.setDomain(values, named: build.earlier)
        // HTTP storage, caches and window state macOS keeps for an app that shows windows, which a hidden run may not.
        for (folder, file) in [("HTTPStorages/\(build.earlier)", "httpstorages.sqlite"), ("Caches/\(build.earlier)", "Cache.db"),
                               ("Saved Application State/\(build.earlier).savedState", "data.data")] {
            let url = build.library.appending(path: folder)
            guard !fm.fileExists(atPath: url.path(percentEncoded: false)) else { continue }
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("macOS".utf8).write(to: url.appending(path: file))
        }
        XCTAssertTrue(fm.fileExists(atPath: build.library.appending(path: "WebKit/\(build.earlier)/WebsiteDataStore").path(percentEncoded: false)))

        // Kept to start each round from: the files, and the preferences.
        try fm.createDirectory(at: build.stash, withIntermediateDirectories: true)
        for folder in build.identifierFolders(build.earlier) + ["Application Support/Loom"] {
            let source = build.library.appending(path: folder)
            guard fm.fileExists(atPath: source.path(percentEncoded: false)) else { continue }
            let target = build.stash.appending(path: folder)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: target)
        }
        try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
            .write(to: build.stash.appending(path: "preferences.plist"))
    }

    /// Puts back what the earlier copy left, with nothing under the current names.
    func restoreEarlierBuild(_ build: EarlierBuild) throws {
        cleanUp(build)
        let fm = FileManager.default
        for folder in build.identifierFolders(build.earlier) + ["Application Support/Loom"] {
            let source = build.stash.appending(path: folder)
            guard fm.fileExists(atPath: source.path(percentEncoded: false)) else { continue }
            let target = build.library.appending(path: folder)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: target)
        }
        let values = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: build.stash.appending(path: "preferences.plist")), format: nil) as? [String: Any])
        SystemPreferenceDomains().setDomain(values, named: build.earlier)
    }

    /// The visits the messenger extension's storage counted, from its page marker.
    /// Nil when the page has no reply yet.
    func visits(in tab: [String: Any]) -> Int? {
        guard let message = (tab["pageMarkers"] as? [String: Any])?["loonMessenger"] as? String,
              let parsed = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any] else { return nil }
        return (parsed["reply"] as? [String: Any])?["visits"] as? Int
    }

    /// Launches the renamed copy twice on its default library folder, first with the Chromium profile selected,
    /// then with the WebKit one, and checks every value the earlier copy left is there, under the current names.
    func expectRenamedBuildReadsEverything(_ build: EarlierBuild, server: FixtureServer, work: URL, round: String,
                                           file: StaticString = #filePath, line: UInt = #line) async throws {
        let newApp = build.newApp.path(percentEncoded: false)
        let chromium = try await runPackaged(newApp, data: build.loon, receipt: work.appending(path: "\(round)-chromium.json"),
                                             urls: [server.url("/cookie")])
        XCTAssertEqual(chromium.status, 0, "\(round): \(chromium.receipt)", file: file, line: line)
        XCTAssertEqual(chromium.receipt["profileIdentifier"] as? String, build.chromiumProfile, round, file: file, line: line)
        let chromiumTitle = (chromium.receipt["tabs"] as? [[String: Any]])?.first?["title"] as? String ?? ""
        XCTAssertTrue(chromiumTitle.contains("loon_site=chromium"), "\(round): the Chromium profile's cookie: \(chromiumTitle)",
                      file: file, line: line)

        let store = try LoonStore(url: build.loon.appending(path: StorageNames.database))
        try store.perform(.selectProfile(ProfileID(try XCTUnwrap(UUID(uuidString: build.webKitProfile)))))
        store.close()
        let webKit = try await runPackaged(newApp, data: build.loon, receipt: work.appending(path: "\(round)-webkit.json"),
                                           urls: [server.url("/cookie"), server.url("/site-data-read"), server.url("/page/ext")])
        XCTAssertEqual(webKit.status, 0, "\(round): \(webKit.receipt)", file: file, line: line)
        XCTAssertEqual(webKit.receipt["profileIdentifier"] as? String, build.webKitProfile, round, file: file, line: line)
        let tabs = webKit.receipt["tabs"] as? [[String: Any]] ?? []
        XCTAssertEqual(tabs.count, 3, round, file: file, line: line)
        let titles = tabs.compactMap { $0["title"] as? String }
        XCTAssertTrue(titles.first?.contains("loon_site=kept") == true, "\(round): the WebKit cookie: \(titles)", file: file, line: line)
        XCTAssertEqual(titles.dropFirst().first, "Read kept", "\(round): the site's localStorage", file: file, line: line)
        // The content script pings from each page and the extension adds one to its stored count, so every count is
        // above what the earlier copy saw only if its storage came over; a lost one counts from 1 again.
        let counted = tabs.compactMap { visits(in: $0) }
        XCTAssertFalse(counted.isEmpty, "\(round): the extension replied: \(tabs)", file: file, line: line)
        XCTAssertGreaterThan(counted.min() ?? 0, build.earlierVisits, "\(round): the extension's storage kept its visits",
                             file: file, line: line)
        let restoredProfile = try XCTUnwrap(webKit.receipt["profiles"] as? [String], file: file, line: line)
        XCTAssertEqual(Set(restoredProfile).count, 2, "\(round): both profiles", file: file, line: line)

        // Everything is under the current names, nothing under the earlier ones.
        let fm = FileManager.default
        for folder in build.identifierFolders(build.earlier) + ["Application Support/Loom"] {
            XCTAssertFalse(fm.fileExists(atPath: build.library.appending(path: folder).path(percentEncoded: false)),
                           "\(round): \(folder) is gone", file: file, line: line)
        }
        XCTAssertTrue(fm.fileExists(atPath: build.library.appending(path: "WebKit/\(build.current)/WebsiteDataStore").path(percentEncoded: false)),
                      round, file: file, line: line)
        let files = try fm.contentsOfDirectory(atPath: build.loon.path(percentEncoded: false))
        XCTAssertTrue(files.contains(StorageNames.database), "\(round): \(files)", file: file, line: line)
        XCTAssertEqual(files.filter { $0.hasPrefix("loom.") }, [], round, file: file, line: line)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: build.loon.appending(path: "Backups").path(percentEncoded: false))
            .filter { $0.hasPrefix("loo") }.sorted().first, "loon-daily-2026-12-09.sqlite", round, file: file, line: line)
        let preferences = SystemPreferenceDomains()
        // A removed domain reads back as nil on macOS 26 and as an empty one on macOS 27.
        XCTAssertEqual(preferences.domain(build.earlier)?.count ?? 0, 0, "\(round): the earlier preferences are gone", file: file, line: line)
        let moved = preferences.domain(build.current) ?? [:]
        XCTAssertEqual(moved[AppIcon.Choice.key] as? String, "stargazer", "\(round): the App Icon choice", file: file, line: line)
        // The renamed build's window takes the Loom-named frame over under its Loon name when it saves a frame
        // (`setFrameAutosaveName(_:replacing:)`, StorageNamesTests); a hidden run may not save one. Either way the
        // frame is in the current domain, unchanged, under exactly one of the two names.
        let frames = [StorageNames.browserWindowFrame, StorageNames.Legacy.loom.browserWindowFrame]
            .compactMap { moved["NSWindow Frame \($0)"] as? String }
        XCTAssertEqual(frames.map { $0.split(separator: " ").prefix(4) }, [build.frame.split(separator: " ").prefix(4)],
                       "\(round): the window opens where it was", file: file, line: line)
    }

    /// The earlier build's cookie, site storage, extension storage, Chromium cookie, library, backup copy, window
    /// frame and App Icon choice all appear in the renamed build's first launch.
    func testRenamedBuildKeepsEverythingTheBuildBeforeTheRenameWrote() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-rename-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        var build = try runEarlierBuild(appPath, server: server, work: work)
        defer { cleanUp(build) }
        try await seedEarlierBuild(&build, server: server, work: work)
        try await expectRenamedBuildReadsEverything(build, server: server, work: work, round: "first launch")
    }

    /// The renamed build's launch is stopped after each step of the move, as a crash there would stop it, by running
    /// the launch's own move with that stop; the next launch of the renamed build finishes it with nothing lost.
    func testAStopAfterAnyStepOfTheMoveIsFinishedByTheRenamedBuild() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-rename-stops-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        var build = try runEarlierBuild(appPath, server: server, work: work)
        defer { cleanUp(build) }
        try await seedEarlierBuild(&build, server: server, work: work)

        let stopped = CoreError.database(code: -1, message: "stopped")
        let stops: [(String, IdentifierMove.Step?, LibraryRename.Step?)] =
            IdentifierMove.Step.allCases.map { ("\($0)", $0, nil) }
            + [LibraryRename.Step.movedFolder, .leftWAL, .movedDatabase, .movedBackup, .removedLegacyLock].map { ("\($0)", nil, $0) }
        for (name, identifierStep, libraryStep) in stops {
            try restoreEarlierBuild(build)
            let move = build.move
            XCTAssertThrowsError(try LibraryRename.run(
                directory: build.loon, database: StorageNames.database, earlier: StorageNames.Legacy.libraries(home: build.home),
                whileLocked: { () throws(CoreError) in try move.run(afterStep: { $0 == identifierStep ? stopped : nil }) },
                afterStep: { $0 == libraryStep ? stopped : nil })) { XCTAssertEqual($0 as? CoreError, stopped, name) }
            try await expectRenamedBuildReadsEverything(build, server: server, work: work, round: "stop after \(name)")
        }
    }

    /// While the earlier build runs, the renamed build waits, then says to quit it and moves nothing; once it quit,
    /// the renamed build moves everything. Website data under both identifiers is refused, naming both, untouched.
    func testTheRenamedBuildWaitsForTheEarlierBuildAndRefusesDataUnderBothIdentifiers() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-rename-refusals-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        var build = try runEarlierBuild(appPath, server: server, work: work)
        defer { cleanUp(build) }
        try await seedEarlierBuild(&build, server: server, work: work)
        let fm = FileManager.default
        /// Every path under the library folders and both identifiers' website data folders.
        func snapshot() throws -> [String] {
            let roots = ["Application Support/Loom", "Application Support/Loon"]
                + ["WebKit", "HTTPStorages"].flatMap { ["\($0)/\(build.earlier)", "\($0)/\(build.current)"] }
            return try roots.flatMap { root -> [String] in
                let url = build.library.appending(path: root)
                guard fm.fileExists(atPath: url.path(percentEncoded: false)) else { return [] }
                return try [root] + fm.subpathsOfDirectory(atPath: url.path(percentEncoded: false)).map { "\(root)/\($0)" }
            }.sorted()
        }
        /// Launches the renamed copy on its default library folder, which it refuses to open.
        func refusedLaunch(_ name: String) throws -> (status: Int32, receipt: [String: Any]) {
            let receipt = work.appending(path: name)
            let process = Process()
            process.executableURL = build.newApp.appending(path: "Contents/MacOS/Loon")
            process.arguments = ["--background-check", receipt.path(percentEncoded: false), "--data-dir", build.loon.path(percentEncoded: false)]
            try process.run()
            process.waitUntilExit()
            return (process.terminationStatus,
                    try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as? [String: Any]))
        }

        // The earlier copy, still open on the Loom library.
        try restoreEarlierBuild(build)
        let holding = Process()
        holding.executableURL = build.oldApp.appending(path: "Contents/MacOS/Loon")
        holding.arguments = ["--background-check", work.appending(path: "holding.json").path(percentEncoded: false),
                             "--data-dir", build.loom.path(percentEncoded: false), "--hold"]
        try holding.run()
        defer { if holding.isRunning { holding.terminate() } }
        let started = Date()
        while !fm.fileExists(atPath: work.appending(path: "holding.json").path(percentEncoded: false)), Date().timeIntervalSince(started) < 60 {
            try await Task.sleep(for: .milliseconds(100))
        }
        // The open earlier copy may still write inside its own folders, so only what lies under the current names is
        // compared: nothing may appear there.
        func underCurrentNames() throws -> [String] { try snapshot().filter { !$0.contains("Loom") && !$0.contains(build.earlier) } }
        XCTAssertEqual(try underCurrentNames(), [])
        let waited = Date()
        let refused = try refusedLaunch("refused-running.json")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(waited), 5, "the renamed build waited for the earlier one to quit")
        XCTAssertEqual(refused.status, 1)
        XCTAssertEqual(refused.receipt["failure"] as? String,
                       BrowserApplication.describe(CoreError.earlierAppRunning(build.earlier), context: .open))
        XCTAssertEqual(try underCurrentNames(), [], "nothing moved while the earlier build ran")
        // The open copy is this build, which gave its database the current file name inside the Loom folder it was
        // given; the folder itself stays where it was.
        XCTAssertTrue(fm.fileExists(atPath: build.loom.path(percentEncoded: false)))
        XCTAssertTrue(fm.fileExists(atPath: build.library.appending(path: "WebKit/\(build.earlier)").path(percentEncoded: false)))
        XCTAssertNotNil(SystemPreferenceDomains().domain(build.earlier))
        holding.terminate()
        holding.waitUntilExit()
        try await expectRenamedBuildReadsEverything(build, server: server, work: work, round: "after the earlier build quit")

        // Website data under both identifiers.
        try restoreEarlierBuild(build)
        let newer = build.library.appending(path: "WebKit/\(build.current)/WebsiteDataStore/newer/Cookies.binarycookies")
        try fm.createDirectory(at: newer.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("newer".utf8).write(to: newer)
        let both = try snapshot()
        let conflict = try refusedLaunch("refused-both.json")
        XCTAssertEqual(conflict.status, 1)
        let failure = try XCTUnwrap(conflict.receipt["failure"] as? String)
        for identifier in [build.earlier, build.current] {
            XCTAssertTrue(failure.contains(build.library.appending(path: "WebKit/\(identifier)").path(percentEncoded: false)), failure)
        }
        XCTAssertEqual(try snapshot(), both, "nothing moved, merged or removed")
        XCTAssertNotNil(SystemPreferenceDomains().domain(build.earlier))
    }
}
