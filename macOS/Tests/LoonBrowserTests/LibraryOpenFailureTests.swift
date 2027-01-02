// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import SQLite3
import XCTest
@testable import LoonBrowser

/// A library that cannot be opened is reported as exactly that, in plain words, with the buttons that can put it right:
/// a damaged or foreign file is set aside, renamed, for a new library or the last backup; a library from a newer Loon
/// names both formats; one another copy holds offers that copy; a full disk asks for space. Nothing is deleted.
/// Driven through the real launch path (`AppDelegate.openLibrary`) with the error window unshown and the library,
/// once it opens, in hidden windows.
@MainActor
final class LibraryOpenFailureTests: ShellTestCase {
    override var startsWithBlankTab: Bool { false }
    var database: URL { dataDirectory.appending(path: StorageNames.database) }
    var backups: URL { dataDirectory.appending(path: "Backups", directoryHint: .isDirectory) }
    private var delegates: [AppDelegate] = []
    private var quits = 0
    /// The day a file set aside is named after: 9 December 2026, 2:05 PM here.
    private let recoveryDay = DateComponents(calendar: .current, year: 2026, month: 12, day: 9, hour: 14, minute: 5).date!

    override func setUp() async throws {
        try await super.setUp()
        // Each test plants its own library in the base class's folder, so the library it opened is closed and removed.
        browser.shutDown()
        browser = nil
        window = nil
        try emptyDataFolder()
    }

    private func emptyDataFolder() throws {
        for file in try FileManager.default.contentsOfDirectory(at: dataDirectory, includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: file)
        }
    }

    override func tearDown() async throws {
        for delegate in delegates { delegate.errorWindow?.close() }
        delegates = []
        try await super.tearDown()
    }

    private func launch(runningCopy: RunningCopy? = nil, file: StaticString = #filePath, line: UInt = #line,
                        configure: (AppDelegate) -> Void = { _ in }) -> AppDelegate {
        var options = LaunchOptions.defaults(home: dataDirectory)
        options.dataDirectory = dataDirectory
        let delegate = AppDelegate(options: options)
        delegate.hidden = true
        delegate.now = { [recoveryDay] in recoveryDay }
        delegate.findRunningCopy = { runningCopy }
        delegate.quit = { [weak self] in self?.quits += 1 }
        configure(delegate)
        delegates.append(delegate)
        delegate.openLibrary()
        adoptLibrary(of: delegate)
        XCTAssertFalse(delegate.errorWindow?.isVisible ?? false, "the error window is never ordered on screen", file: file, line: line)
        XCTAssertFalse(NSApp.isActive, file: file, line: line)
        return delegate
    }

    /// Hands a library the delegate opened to the base class, which closes it and removes its profiles' data.
    private func adoptLibrary(of delegate: AppDelegate) {
        guard let opened = delegate.browser else { return }
        browser = opened
        window = opened.windows.first
        profileIDs.formUnion(opened.state.profiles.keys.map(\.rawValue))
    }

    private func view(of delegate: AppDelegate, file: StaticString = #filePath, line: UInt = #line) throws -> LibraryErrorView {
        try XCTUnwrap(delegate.errorWindow?.contentView as? LibraryErrorView, file: file, line: line)
    }

    private func message(of delegate: AppDelegate) throws -> String { try view(of: delegate).messageLabel.stringValue }

    private func buttons(of delegate: AppDelegate) throws -> [String] { try view(of: delegate).buttons.map(\.title) }

    /// The copies the window lists, top to bottom: each one's date, what the window says of it, and whether it can be chosen.
    private func listed(in delegate: AppDelegate) throws -> [String] {
        try view(of: delegate).copyButtons.map { "\($0.accessibilityLabel() ?? "") \($0.isEnabled ? "offered" : "not offered")" }
    }

    private func date(_ saved: Date) -> String { saved.formatted(date: .long, time: .shortened) }

    /// Makes Loon refuse the library in `file`, as a row it cannot read does.
    private func plantBadRow(in file: URL) throws {
        let saved = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.modificationDate]
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path(percentEncoded: false), &handle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "INSERT INTO meta (key, value) VALUES ('pending_profile_removal:not-a-uuid', '0')",
                                    nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        if let saved { try FileManager.default.setAttributes([.modificationDate: saved], ofItemAtPath: file.path(percentEncoded: false)) }
    }

    private func press(_ action: LibraryErrorView.Action, in delegate: AppDelegate, file: StaticString = #filePath, line: UInt = #line) throws {
        try XCTUnwrap(view(of: delegate).button(action), "the window offers \(action.title)", file: file, line: line).performClick(nil)
        adoptLibrary(of: delegate)
    }

    /// Draws the error window offscreen into LOON_TEST_ARTIFACTS, light as `<name>.png` and dark as `<name>-dark.png`.
    private func renderErrorView(of delegate: AppDelegate, _ name: String) throws {
        let view = try view(of: delegate)
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            view.window?.appearance = NSAppearance(named: appearance)
            try saveViewScreenshot(name + suffix, view: view)
        }
    }

    private func assertOpenFailure(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(text.contains("The library file is damaged") || text.contains("isn’t a Loon library"), text, file: file, line: line)
        XCTAssertFalse(text.contains("save that change"), text, file: file, line: line)
        XCTAssertFalse(text.contains("Nothing was changed"), text, file: file, line: line)
        XCTAssertFalse(text.localizedCaseInsensitiveContains("try again"), text, file: file, line: line)
        XCTAssertTrue(text.contains("Loon keeps the file that didn’t open."), text, file: file, line: line)
    }

    /// Intent, from the careful review of the Arc password import: copies of Arc's files that a quit or crash left
    /// mid-read are deleted at the next launch, and nothing else in that folder is.
    func testALaunchDeletesCopiesOfArcsFilesAQuitLeftBehind() throws {
        let scratch = dataDirectory.appending(path: "scratch", directoryHint: .isDirectory)
        for name in ["arc-logins-1", "arc-cookies-2", "arc-history-3", "keep-me"] {
            try FileManager.default.createDirectory(at: scratch.appending(path: name), withIntermediateDirectories: true)
        }
        let delegate = launch { $0.arcCopiesFolder = scratch }
        XCTAssertNotNil(delegate.browser, "the library opened")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch.path(percentEncoded: false)), ["keep-me"])
    }

    func testGarbageLibraryIsReportedAsAnOpenFailureAndLeftUntouched() throws {
        let junk = Data(repeating: 0x5A, count: 8192)
        try junk.write(to: database)
        let delegate = launch()
        XCTAssertNil(delegate.browser)
        assertOpenFailure(try message(of: delegate))
        XCTAssertEqual(try Data(contentsOf: database), junk)
    }

    func testTruncatedLibraryIsReportedAsAnOpenFailureAndLeftUntouched() throws {
        let valid = try seededLibrary()
        let truncated = valid.prefix(valid.count / 2 + 100)
        try Data(truncated).write(to: database)
        let delegate = launch()
        XCTAssertNil(delegate.browser)
        assertOpenFailure(try message(of: delegate))
        XCTAssertEqual(try Data(contentsOf: database), Data(truncated))
    }

    func testMalformedPendingRemovalRecordIsReportedAsAnOpenFailureAndLeftUntouched() throws {
        _ = try seededLibrary()
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path(percentEncoded: false), &handle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "INSERT INTO meta (key, value) VALUES ('pending_profile_removal:not-a-uuid', '0')",
                                    nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        let before = try Data(contentsOf: database)
        let delegate = launch()
        XCTAssertNil(delegate.browser)
        assertOpenFailure(try message(of: delegate))
        XCTAssertEqual(try Data(contentsOf: database), before)
    }

    /// An upgrade first copies the library to `Backups`; when that copy cannot be written (here the folder is
    /// read-only) the library is not upgraded, and the window names the copy and offers Try Again, which copies,
    /// upgrades and opens the library once the folder can be written.
    func testAFailedCopyBeforeAnUpgradeIsReportedAndTheLibraryIsNotUpgraded() throws {
        try writeSchemaTwoLibrary()
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: backups.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: backups.path(percentEncoded: false)) }
        let before = try Data(contentsOf: database)

        let delegate = launch()
        XCTAssertNil(delegate.browser)
        XCTAssertEqual(try buttons(of: delegate), ["Quit", "Show in Finder", "Try Again"])
        let text = try message(of: delegate)
        XCTAssertTrue(text.hasPrefix("Loon couldn’t save a copy of the library to Backups/loon-v2-"), text)
        XCTAssertTrue(text.contains(".sqlite in its folder (Permission denied), so it didn’t upgrade the library for this version of Loon."), text)
        XCTAssertEqual(try Data(contentsOf: database), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backups.path(percentEncoded: false)), [])
        try renderErrorView(of: delegate, "failed-copy")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: backups.path(percentEncoded: false))
        try press(.tryAgain, in: delegate)

        XCTAssertNotNil(delegate.browser, "the library opened")
        XCTAssertNil(delegate.errorWindow)
        let copies = try FileManager.default.contentsOfDirectory(atPath: backups.path(percentEncoded: false))
        XCTAssertEqual(copies.count, 1, "\(copies)")
        XCTAssertTrue(copies.allSatisfy { $0.hasPrefix("loon-v2-") && $0.hasSuffix(".sqlite") }, "\(copies)")
        XCTAssertEqual(try userVersion(of: database), try supportedFormat())
    }

    /// When the upgrade of a library from an earlier format fails Loon's checks (here a malformed record of a profile
    /// being removed), the window says this version could not update it, never that it is damaged, and offers the copy
    /// that loads. The library is kept as an older one, not a damaged one.
    func testALibraryThisVersionCannotUpdateIsNotCalledDamaged() throws {
        _ = try plantBackup("loon-daily-2026-12-08.sqlite", spaceName: "Trips", saved: recoveryDay - 86_400)
        try writeSchemaTwoLibrary()
        try plantBadRow(in: database)

        let delegate = launch()

        XCTAssertNil(delegate.browser)
        XCTAssertEqual(try buttons(of: delegate), ["Quit", "Show in Finder", "Start with a New Library", "Open Copy"])
        XCTAssertEqual(try message(of: delegate), "This version of Loon couldn’t update the library. An earlier version may still open it. "
            + "You can go back to a copy; backups leave out History. Loon keeps the file that didn’t open.")
        try renderErrorView(of: delegate, "failed-update")

        try press(.openCopy, in: delegate)

        let opened = try XCTUnwrap(delegate.browser)
        XCTAssertEqual(Set(opened.state.spaces.values.map(\.name)), ["Home", "Trips"])
        XCTAssertEqual(try userVersion(of: dataDirectory.appending(path: "loon-older-2026-12-09.sqlite")), 2)
    }

    func testFailedEditsKeepTheSaveChangeWording() {
        let error = CoreError.database(code: SQLITE_IOERR, message: "disk I/O error")
        let edit = BrowserApplication.describe(error)
        XCTAssertEqual(edit, "Loon couldn’t save that change (disk I/O error). Nothing was changed; try again.")
        XCTAssertEqual(BrowserApplication.describe(error, context: .edit), edit)
        let open = BrowserApplication.describe(error, context: .open)
        XCTAssertEqual(open, "Loon couldn’t read the library file (disk I/O error).")
    }

    /// The approved plan shows a library in a locked folder without changing it. It is whole, so what a refused change
    /// says names the folder and never damage.
    func testARefusedChangeInALockedFolderNamesTheFolder() {
        XCTAssertEqual(BrowserApplication.describe(CoreError.libraryNotUpgraded),
                       "Loon can’t change this library until it can write to the library’s folder, where it saves a copy before "
                           + "upgrading the library for this version of Loon.")
    }

    // MARK: Recovery (library error recovery: a real way out of every library error at launch)

    /// A damaged library with the write-ahead log and shared memory files SQLite keeps beside it, damaged too.
    /// Start with a New Library renames all three to `loon-damaged-<date>`, with their bytes as they were, and opens a
    /// new library; Try Again is not offered.
    func testADamagedLibraryStartsANewOneAndKeepsTheDamagedFilesBesideIt() throws {
        try Data(repeating: 0x5A, count: 8192).write(to: database)
        try Data(repeating: 0xA5, count: 4152).write(to: companion("-wal"))
        try Data(repeating: 0x3C, count: 32768).write(to: companion("-shm"))
        let delegate = launch()
        XCTAssertNil(delegate.browser)
        XCTAssertEqual(try buttons(of: delegate), ["Quit", "Show in Finder", "Start with a New Library"])
        let text = try message(of: delegate)
        XCTAssertTrue(text.hasPrefix("The library file is damaged. Loon keeps the file that didn’t open."), text)
        try renderErrorView(of: delegate, "damaged")
        let before = try ["", "-wal", "-shm"].map { try Data(contentsOf: companion($0)) }

        try press(.startNew, in: delegate)

        let opened = try XCTUnwrap(delegate.browser, "a new library opened")
        XCTAssertNil(delegate.errorWindow)
        XCTAssertEqual(opened.state.spaces.values.map(\.name), ["Home"], "the new library is empty")
        let setAside = try ["", "-wal", "-shm"].map { try Data(contentsOf: dataDirectory.appending(path: "loon-damaged-2026-12-09.sqlite" + $0)) }
        XCTAssertEqual(setAside, before)
        XCTAssertEqual(before[0], Data(repeating: 0x5A, count: 8192))
    }

    /// A SQLite file another app made, where the library goes, is set aside the same way; a name an earlier recovery
    /// that day already took is left alone and the new one takes the next number.
    func testAForeignFileIsSetAsideUnderTheNextFreeName() throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path(percentEncoded: false), &handle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE notes (body TEXT); INSERT INTO notes VALUES ('groceries');", nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        let earlier = Data("an earlier damaged library".utf8)
        try earlier.write(to: dataDirectory.appending(path: "loon-damaged-2026-12-09.sqlite"))
        let delegate = launch()
        XCTAssertEqual(try buttons(of: delegate), ["Quit", "Show in Finder", "Start with a New Library"])
        XCTAssertTrue(try message(of: delegate).hasPrefix("The library file isn’t a Loon library."))

        try press(.startNew, in: delegate)

        XCTAssertNotNil(delegate.browser)
        XCTAssertEqual(try Data(contentsOf: dataDirectory.appending(path: "loon-damaged-2026-12-09.sqlite")), earlier)
        XCTAssertEqual(try notes(in: dataDirectory.appending(path: "loon-damaged-2026-12-09-2.sqlite")), ["groceries"])
    }

    /// A new library names none of the damaged one's profiles, and Loon's launch clean-ups delete the easel pictures
    /// and Chromium folder of a profile the library does not name. Those of the library set aside stay, at the launch
    /// that opens the new library and the next, so they are there if it is brought back.
    func testStartWithANewLibraryKeepsTheFilesOfTheProfilesTheDamagedOneHad() throws {
        let files = try plantProfileFiles(ProfileID())
        try Data(repeating: 0x5A, count: 8192).write(to: database)
        let delegate = launch()

        try press(.startNew, in: delegate)

        XCTAssertNotNil(delegate.browser)
        XCTAssertEqual(try contents(of: files), files)
        browser.shutDown()
        browser = nil
        window = nil
        let next = launch()
        XCTAssertNotNil(next.browser, "the new library opened again")
        XCTAssertEqual(try contents(of: files), files, "kept at the next launch too")
    }

    /// Open Copy sets the damaged library aside the same way, keeping the files of a profile the copy does not
    /// name.
    func testOpenCopyKeepsTheFilesOfProfilesTheCopyDoesNotName() throws {
        _ = try plantBackup("loon-daily-2026-12-08.sqlite", spaceName: "Trips",
                            saved: DateComponents(calendar: .current, year: 2026, month: 12, day: 8, hour: 18, minute: 30).date!)
        let files = try plantProfileFiles(ProfileID())
        try Data(repeating: 0x5A, count: 8192).write(to: database)
        let delegate = launch()

        try press(.openCopy, in: delegate)

        let opened = try XCTUnwrap(delegate.browser)
        XCTAssertEqual(Set(opened.state.spaces.values.map(\.name)), ["Home", "Trips"])
        XCTAssertEqual(try contents(of: files), files)
    }

    /// A copy names the profiles of the library it was saved from, but not the easel pictures added after it was saved.
    /// Open Copy keeps those for the library it sets aside, at the launch that opens the copy and the next, while
    /// a picture no library names that is saved after the recovery, as a crash can leave, is still removed.
    func testOpenCopyKeepsPicturesSavedAfterTheCopyInAProfileItNames() async throws {
        let copy = try plantBackup("loon-daily-2026-12-08.sqlite", spaceName: "Trips",
                                   saved: DateComponents(calendar: .current, year: 2026, month: 12, day: 8, hour: 18, minute: 30).date!)
        let profile = try XCTUnwrap(try profiles(in: copy).first)
        let savedAfterCopy = try plantPicture(in: profile)
        try Data(repeating: 0x5A, count: 8192).write(to: database)
        let delegate = launch()

        try press(.openCopy, in: delegate)

        let opened = try XCTUnwrap(delegate.browser)
        // The sweep runs once the launch's first window is up.
        try await wait("the launch's upkeep") { !opened.launchUpkeepIsPending }
        XCTAssertNotNil(opened.state.profiles[profile], "the copy names the profile")
        XCTAssertEqual(try contents(of: savedAfterCopy), savedAfterCopy)
        let leftover = try plantPicture(in: profile)
        browser.shutDown()
        browser = nil
        window = nil
        let next = launch()
        let reopened = try XCTUnwrap(next.browser, "the copy opened again")
        try await wait("the launch's upkeep") { !reopened.launchUpkeepIsPending }
        XCTAssertEqual(try contents(of: savedAfterCopy), savedAfterCopy, "kept at the next launch too")
        for file in leftover.keys {
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)), "a later leftover is removed")
        }
    }

    /// The window lists every copy by date, the newest first, with what it holds, and offers only those that load: here
    /// the newest copy has a row Loon refuses, so the next is chosen. Open Copy puts that one in place of the damaged
    /// file, which is set aside, and leaves the copy in its folder.
    func testTheWindowListsEveryCopyAndOffersOnlyThoseThatLoad() throws {
        try Data(repeating: 0x5A, count: 8192).write(to: database)
        let none = launch()
        XCTAssertFalse(try buttons(of: none).contains("Open Copy"), "no copies, no button")
        XCTAssertEqual(try listed(in: none), [])

        let bad = recoveryDay - 86_400, good = recoveryDay - 2 * 86_400, older = recoveryDay - 8 * 86_400, setAside = recoveryDay - 9 * 86_400
        try plantBadRow(in: plantBackup("loon-daily-2026-12-08.sqlite", spaceName: "Bad", saved: bad))
        let daily = try plantBackup("loon-daily-2026-12-07.sqlite", spaceName: "Trips", saved: good)
        _ = try plantBackup("loon-v\(try supportedFormat())-20261201T090000Z.sqlite", spaceName: "Older", saved: older)
        let newer = try plantBackup("loon-newer-2026-11-30.sqlite", spaceName: "Newer", saved: setAside, in: dataDirectory)
        try setUserVersion(try supportedFormat() + 1, of: newer)
        // A copy still being written has another name and is not listed.
        _ = try plantBackup("loon-daily-2026-12-09.sqlite.partial", spaceName: "Partial", saved: recoveryDay)
        let keptBytes = try Data(contentsOf: daily)

        let delegate = launch()

        XCTAssertEqual(try listed(in: delegate), [
            "\(date(bad)), Damaged not offered",
            "\(date(good)), 2 spaces, 0 tabs offered",
            "\(date(older)), 2 spaces, 0 tabs offered",
            "\(date(setAside)), Needs a newer Loon not offered",
        ])
        XCTAssertEqual(try view(of: delegate).copyButtons.map(\.state), [.off, .on, .off, .off])
        XCTAssertEqual(try buttons(of: delegate), ["Quit", "Show in Finder", "Start with a New Library", "Open Copy"])
        XCTAssertEqual(try message(of: delegate), "The library file is damaged. You can go back to a copy; backups leave out "
            + "History. Loon keeps the file that didn’t open.")
        try renderErrorView(of: delegate, "damaged-with-backup")

        try view(of: delegate).copyButtons[2].performClick(nil)
        XCTAssertEqual(try view(of: delegate).copyButtons.map(\.state), [.off, .off, .on, .off])
        try view(of: delegate).copyButtons[1].performClick(nil)
        try press(.openCopy, in: delegate)

        let opened = try XCTUnwrap(delegate.browser)
        XCTAssertEqual(Set(opened.state.spaces.values.map(\.name)), ["Home", "Trips"])
        XCTAssertEqual(try Data(contentsOf: dataDirectory.appending(path: "loon-damaged-2026-12-09.sqlite")),
                       Data(repeating: 0x5A, count: 8192))
        XCTAssertEqual(try Data(contentsOf: daily), keptBytes, "the copy stays in the Backups folder as it was")
    }

    /// More copies than fit scroll, so the buttons below stay on screen.
    func testALongListOfCopiesScrolls() throws {
        for day in 1...12 {
            _ = try plantBackup("loon-damaged-2026-11-\(day + 10).sqlite", spaceName: "Trips", saved: recoveryDay - Double(day) * 86_400,
                                in: dataDirectory)
        }
        let delegate = launch()

        XCTAssertEqual(try view(of: delegate).copyButtons.count, 12)
        let list = try XCTUnwrap(try view(of: delegate).copyButtons[0].enclosingScrollView)
        XCTAssertLessThan(list.frame.height, try XCTUnwrap(list.documentView).frame.height)
        XCTAssertEqual(list.contentView.bounds.minY, 0, "the newest shows first")
        try renderErrorView(of: delegate, "many-copies")
    }

    // MARK: A missing library

    /// With the library file gone or empty and a copy or a set-aside library there, Loon opens no empty library over it:
    /// it shows the window, and neither sign-ins nor easel pictures go. The copy chosen opens with them still there.
    func testAMissingLibraryWithACopyShowsTheWindowAndDeletesNothing() async throws {
        for (setAside, empty) in [(false, false), (false, true), (true, false)] {
            let copy = try plantBackup(setAside ? "loon-damaged-2026-12-08.sqlite" : "loon-daily-2026-12-08.sqlite", spaceName: "Trips",
                                       saved: recoveryDay - 86_400, in: setAside ? dataDirectory : backups)
            let files = try plantProfileFiles(ProfileID())
            if empty { try Data().write(to: database) }

            let delegate = launch()

            XCTAssertNil(delegate.browser, "no empty library opened")
            XCTAssertEqual(try message(of: delegate), "The library file is missing or empty. You can go back to a copy; backups "
                + "leave out History.")
            XCTAssertEqual(try buttons(of: delegate), ["Quit", "Show in Finder", "Start with a New Library", "Open Copy"])
            XCTAssertEqual(try contents(of: files), files)
            try renderErrorView(of: delegate, "missing")

            try press(.openCopy, in: delegate)

            let opened = try XCTUnwrap(delegate.browser)
            try await wait("the launch's upkeep") { !opened.launchUpkeepIsPending }
            XCTAssertEqual(Set(opened.state.spaces.values.map(\.name)), ["Home", "Trips"])
            XCTAssertEqual(try contents(of: files), files)
            XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
            browser.shutDown()
            browser = nil
            window = nil
            try emptyDataFolder()
        }
    }

    /// Start with a New Library opens an empty one over a missing library, which the next launch opens without asking.
    func testAMissingLibraryCanBeStartedAnew() throws {
        _ = try plantBackup("loon-daily-2026-12-08.sqlite", spaceName: "Trips", saved: recoveryDay - 86_400)
        let files = try plantProfileFiles(ProfileID())
        let delegate = launch()

        try press(.startNew, in: delegate)

        XCTAssertEqual(try XCTUnwrap(delegate.browser).state.spaces.values.map(\.name), ["Home"])
        XCTAssertEqual(try contents(of: files), files)
        browser.shutDown()
        browser = nil
        window = nil
        XCTAssertNotNil(launch().browser)
    }

    /// With no copy there is nothing to go back to, so a new library opens, and what the lost one's profiles kept stays.
    func testAMissingLibraryWithNoCopyOpensANewOneAndDeletesNothing() async throws {
        let files = try plantProfileFiles(ProfileID())
        let log = Data("rows only the log holds".utf8)
        try log.write(to: companion("-wal"))
        for _ in 1...2 {
            let opened = try XCTUnwrap(launch().browser)
            try await wait("the launch's upkeep") { !opened.launchUpkeepIsPending }
            XCTAssertEqual(try contents(of: files), files)
            browser.shutDown()
            browser = nil
            window = nil
        }
        let kept = try FileManager.default.contentsOfDirectory(atPath: dataDirectory.path(percentEncoded: false))
            .filter { $0.hasPrefix("loon-damaged-") }
        XCTAssertEqual(try kept.map { try Data(contentsOf: dataDirectory.appending(path: $0)) }, [log])
    }

    /// A disk that fails to read the library may still read a copy beside it.
    func testADiskReadErrorOffersTheCopiesBesideTryAgain() throws {
        _ = try plantBackup("loon-daily-2026-12-08.sqlite", spaceName: "Trips", saved: recoveryDay - 86_400)
        _ = try seededLibrary()
        let delegate = launch { delegate in
            delegate.openBrowserOverride = { throw CoreError.database(code: SQLITE_IOERR, message: "disk I/O error") }
        }
        XCTAssertEqual(try buttons(of: delegate), ["Quit", "Show in Finder", "Try Again", "Open Copy"])
        XCTAssertEqual(try message(of: delegate), "Loon couldn’t read the library file (disk I/O error). You can go back to a copy; "
            + "backups leave out History. Loon keeps the file that didn’t open.")
        try renderErrorView(of: delegate, "read-error")

        delegate.openBrowserOverride = nil
        try press(.openCopy, in: delegate)

        XCTAssertEqual(Set(try XCTUnwrap(delegate.browser).state.spaces.values.map(\.name)), ["Home", "Trips"])
    }

    /// A library from a newer Loon names the format it is in and the formats this Loon reads, and offers no Try Again.
    /// With a copy saved before that upgrade it offers that copy, not a newer daily one, and keeps the newer library.
    func testANewerLibraryNamesBothFormatsAndOffersTheCopyFromBeforeTheUpgrade() throws {
        _ = try seededLibrary()
        let supported = try supportedFormat()
        let found = supported + 1
        try setUserVersion(found, of: database)
        let without = launch()
        XCTAssertEqual(try buttons(of: without), ["Quit", "Show in Finder"])
        let text = try message(of: without)
        XCTAssertTrue(text.hasPrefix(
            "This library was made by a newer version of Loon. It is in library format \(found), and this Loon reads "
                + "formats up to \(supported). Open it with that newer Loon."), text)
        try renderErrorView(of: without, "newer")

        let upgraded = DateComponents(calendar: .current, year: 2026, month: 12, day: 8, hour: 15).date!
        _ = try plantBackup("loon-v\(supported)-20261208T200000Z.sqlite", spaceName: "Trips", saved: upgraded)
        let newerDaily = try plantBackup("loon-daily-2026-12-09.sqlite", spaceName: "Newer", saved: recoveryDay)
        try setUserVersion(found, of: newerDaily)
        let delegate = launch()
        XCTAssertEqual(try buttons(of: delegate), ["Quit", "Show in Finder", "Open Copy"])
        XCTAssertEqual(try listed(in: delegate), ["\(date(recoveryDay)), Needs a newer Loon not offered",
                                                  "\(date(upgraded)), 2 spaces, 0 tabs offered"])
        try renderErrorView(of: delegate, "newer-with-backup")

        try press(.openCopy, in: delegate)

        let opened = try XCTUnwrap(delegate.browser)
        XCTAssertEqual(Set(opened.state.spaces.values.map(\.name)), ["Home", "Trips"])
        XCTAssertEqual(try userVersion(of: dataDirectory.appending(path: "loon-newer-2026-12-09.sqlite")), found)
    }

    /// Another copy of Loon holding the library is named as such, with Try Again, and Switch to Loon beside it when that
    /// copy is found running; switching brings it forward and quits this copy, which holds nothing.
    func testALibraryInUseOffersSwitchToLoonBesideTryAgain() throws {
        let holder = try LoonStore(url: database)
        defer { holder.close() }
        let notFound = launch()
        XCTAssertEqual(try buttons(of: notFound), ["Quit", "Try Again"])
        XCTAssertTrue(try message(of: notFound).hasPrefix(
            "Another copy of Loon is open and using this library. Quit it, then choose Try Again."))

        let other = OtherLoon()
        let delegate = launch(runningCopy: other)
        XCTAssertEqual(try buttons(of: delegate), ["Quit", "Try Again", "Switch to Loon"])
        XCTAssertTrue(try message(of: delegate).hasPrefix(
            "Another copy of Loon is open and using this library. Switch to it, or quit it and choose Try Again."))
        try renderErrorView(of: delegate, "in-use")

        try press(.switchToRunningCopy, in: delegate)

        XCTAssertEqual(other.broughtForward, 1)
        XCTAssertEqual(quits, 1)
        XCTAssertNil(delegate.browser)
    }

    /// A link another app hands over while the library is held elsewhere waits, keeps this copy open when switching,
    /// and opens once the library does.
    func testALinkSentWhileTheLibraryIsNotOpenOpensOnceItIs() throws {
        let holder = try LoonStore(url: database)
        defer { holder.close() }
        let other = OtherLoon()
        let delegate = launch(runningCopy: other)
        let link = server.url("/page/handed")
        delegate.application(NSApp, open: [link])
        XCTAssertNil(delegate.browser)

        try press(.switchToRunningCopy, in: delegate)
        XCTAssertEqual(other.broughtForward, 1)
        XCTAssertEqual(quits, 0, "quitting now would lose the link")

        holder.close()
        try press(.tryAgain, in: delegate)

        let opened = try XCTUnwrap(delegate.browser)
        XCTAssertEqual(opened.littleWindows.values.map(\.openedURL), [link])
        XCTAssertNil(delegate.errorWindow)
    }

    /// A full disk is named as such, with Try Again, which opens the library once there is room.
    func testAFullDiskGetsItsOwnMessageAndTryAgain() throws {
        let delegate = launch { delegate in
            delegate.openBrowserOverride = { throw CoreError.database(code: SQLITE_FULL, message: "database or disk is full") }
        }
        XCTAssertEqual(try buttons(of: delegate), ["Quit", "Try Again"])
        XCTAssertTrue(try message(of: delegate).hasPrefix(
            "Your Mac’s disk is full, so Loon couldn’t open the library. Free some space, then choose Try Again."))
        try renderErrorView(of: delegate, "disk-full")

        delegate.openBrowserOverride = nil
        try press(.tryAgain, in: delegate)

        XCTAssertNotNil(delegate.browser)
        XCTAssertNil(delegate.errorWindow)
    }

    /// Each kind of failure, as SQLite, the core's lock file and Foundation report it, and whether Try Again is offered:
    /// only where trying again can succeed.
    func testTryAgainIsOfferedOnlyWhereTryingAgainCanHelp() {
        let cases: [(Error, LibraryOpenProblem, tryAgain: Bool)] = [
            (CoreError.database(code: SQLITE_CORRUPT, message: "database disk image is malformed"),
             .damaged("The library file is damaged."), false),
            (CoreError.database(code: SQLITE_NOTADB, message: "file is not a database"),
             .damaged("The library file is damaged."), false),
            (CoreError.database(code: SQLITE_CORRUPT | (5 << 8), message: "database disk image is malformed"),
             .damaged("The library file is damaged."), false),
            (CoreError.notALoonDatabase, .damaged("The library file isn’t a Loon library."), false),
            (CoreError.schemaTooNew(found: 9, supported: 3), .tooNew(found: 9, supported: 3), false),
            (CoreError.storeLocked, .inUse, true),
            (CoreError.database(code: SQLITE_FULL, message: "database or disk is full"), .diskFull, true),
            (CoreError.database(code: ENOSPC, message: "cannot open lock file: No space left on device"), .diskFull, true),
            (NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError,
                     userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))]), .diskFull, true),
            // The system's "permission denied" shares SQLite's "disk is full" number and is not a full disk.
            (CoreError.database(code: EACCES, message: "cannot open lock file: Permission denied"),
             .other("Loon couldn’t read the library file (cannot open lock file: Permission denied)."), true),
            (CoreError.database(code: SQLITE_IOERR, message: "disk I/O error"),
             .unreadable("Loon couldn’t read the library file (disk I/O error)."), true),
            (CoreError.database(code: EIO, message: "cannot open lock file: Input/output error"),
             .unreadable("Loon couldn’t read the library file (cannot open lock file: Input/output error)."), true),
            (CoreError.upgradeFailed("no such column"), .notUpdated, false),
            (CoreError.libraryMissing, .missing, false),
        ]
        for (error, expected, tryAgain) in cases {
            let problem = LibraryOpenProblem(error)
            XCTAssertEqual(problem, expected, "\(error)")
            XCTAssertEqual(problem.actions(copies: [], runningCopy: false).contains(.tryAgain), tryAgain, "\(error)")
        }
    }

    /// With the library not open, clicking the Dock icon or choosing New Window shows the error window again.
    func testTheDockIconAndNewWindowShowTheErrorWindowAgain() throws {
        try Data(repeating: 0x5A, count: 8192).write(to: database)
        let delegate = launch()
        let window = try XCTUnwrap(delegate.errorWindow)
        let text = try message(of: delegate)
        XCTAssertEqual(delegate.errorWindowShowings, 1)
        window.close()

        XCTAssertTrue(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        XCTAssertEqual(delegate.errorWindowShowings, 2)
        delegate.newWindow(nil)
        XCTAssertEqual(delegate.errorWindowShowings, 3)

        XCTAssertTrue(delegate.errorWindow === window)
        XCTAssertEqual(try message(of: delegate), text)
        XCTAssertNil(delegate.browser)
    }

    // MARK: Fixtures

    /// The library the build before site memory wrote, at `database`: today's without the tables schemas 3, 4 and 6 add
    /// and the profiles' engine column schema 5 adds, which SQLite cannot drop because its own check names it. `extra`
    /// is more SQL run on it.
    private func writeSchemaTwoLibrary(extra: String = "") throws {
        _ = try seededLibrary()
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path(percentEncoded: false), &handle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, """
            DROP TABLE site_visits; DROP TABLE history_visits; DROP TABLE boosts;
            CREATE TABLE profiles_before (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, position INTEGER NOT NULL, last_space_id TEXT NOT NULL
            ) STRICT;
            INSERT INTO profiles_before SELECT id, name, position, last_space_id FROM profiles;
            DROP TABLE profiles;
            ALTER TABLE profiles_before RENAME TO profiles;
            PRAGMA user_version = 2;
            """ + extra, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
    }

    /// A real library file, written and closed by the core store.
    private func seededLibrary() throws -> Data {
        let store = try LoonStore(url: database)
        store.close()
        return try Data(contentsOf: database)
    }

    private func companion(_ suffix: String) -> URL { dataDirectory.appending(path: StorageNames.database + suffix) }

    /// A whole copy of a library with a space named `spaceName`, saved at `saved`, in the Backups folder unless told.
    private func plantBackup(_ name: String, spaceName: String, saved: Date, in folder: URL? = nil) throws -> URL {
        let folder = folder ?? backups
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: name)
        let store = try LoonStore(url: copy)
        try store.perform(.createSpace(profileID: store.state.selectedProfile.id, name: spaceName))
        store.close()
        // One file, as LoonCore writes its copies: closing a library leaves its log beside it.
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(copy.path(percentEncoded: false), &handle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "PRAGMA journal_mode = DELETE", nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        try? FileManager.default.removeItem(at: URL(filePath: copy.path(percentEncoded: false) + ".lock"))
        try FileManager.default.setAttributes([.modificationDate: saved], ofItemAtPath: copy.path(percentEncoded: false))
        return copy
    }

    /// A picture an easel item holds, saved by `EaselStorage` in a new easel of `profile` in the data folder's profiles
    /// folder. Returns the file's bytes.
    private func plantPicture(in profile: ProfileID) throws -> [URL: Data] {
        let storage = EaselStorage(profilesDirectory: dataDirectory.appending(path: StorageNames.profiles, directoryHint: .isDirectory))
        let easel = NodeID(), item = EaselItemID()
        let image = NSImage(size: NSSize(width: 40, height: 30), flipped: false) { rect in
            NSColor(srgbRed: 0.1, green: 0.6, blue: 0.6, alpha: 1).setFill()
            rect.fill()
            return true
        }
        let png = try XCTUnwrap(EaselStorage.png(of: image))
        XCTAssertTrue(storage.write(png, profile: profile, easel: easel, item: item))
        return [storage.folder(profile: profile, easel: easel).appending(path: EaselItem.fileName(for: item)): png]
    }

    /// A profile's files as Loon writes them: an easel picture, and a cookie store in its Chromium folder. Returns
    /// each file's bytes.
    private func plantProfileFiles(_ profile: ProfileID) throws -> [URL: Data] {
        let picture = try plantPicture(in: profile)

        // The tests share one Chromium folder, set by the first library opened, which may be gone by now.
        ChromiumEngine.useDataDirectory(dataDirectory)
        let chromium = ChromiumEngine.cacheFolder(of: profile)
        var made = chromium
        while !FileManager.default.fileExists(atPath: made.deletingLastPathComponent().path(percentEncoded: false)) {
            made = made.deletingLastPathComponent()
        }
        addTeardownBlock { [made] in try? FileManager.default.removeItem(at: made) }
        try FileManager.default.createDirectory(at: chromium, withIntermediateDirectories: true)
        let cookies = chromium.appending(path: "Cookies")
        let cookieBytes = Data("SQLite format 3\u{0}a Chromium profile's cookies".utf8)
        try cookieBytes.write(to: cookies)
        return picture.merging([cookies: cookieBytes]) { first, _ in first }
    }

    private func contents(of files: [URL: Data]) throws -> [URL: Data] {
        try files.keys.reduce(into: [:]) { result, file in result[file] = try Data(contentsOf: file) }
    }

    /// The newest library format this Loon reads: the one a library it creates is in.
    private func supportedFormat() throws -> Int {
        let folder = dataDirectory.appending(path: "fresh", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fresh = folder.appending(path: StorageNames.database)
        try LoonStore(url: fresh).close()
        return try userVersion(of: fresh)
    }

    private func userVersion(of file: URL) throws -> Int {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(file.path(percentEncoded: false), &handle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &statement, nil), SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        return Int(sqlite3_column_int(statement, 0))
    }

    private func setUserVersion(_ version: Int, of file: URL) throws {
        let saved = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.modificationDate]
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path(percentEncoded: false), &handle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "PRAGMA user_version = \(version)", nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        if let saved { try FileManager.default.setAttributes([.modificationDate: saved], ofItemAtPath: file.path(percentEncoded: false)) }
    }

    /// The profiles a library file names, read without changing it.
    private func profiles(in file: URL) throws -> [ProfileID] {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(file.path(percentEncoded: false), &handle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT id FROM profiles", -1, &statement, nil), SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        var rows: [ProfileID] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(try XCTUnwrap(UUID(uuidString: String(cString: sqlite3_column_text(statement, 0))).map(ProfileID.init)))
        }
        return rows
    }

    private func notes(in file: URL) throws -> [String] {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(file.path(percentEncoded: false), &handle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT body FROM notes", -1, &statement, nil), SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW { rows.append(String(cString: sqlite3_column_text(statement, 0))) }
        return rows
    }
}

/// Stands in for another running copy of Loon, which the test process cannot start; records being brought forward.
private final class OtherLoon: RunningCopy {
    private(set) var broughtForward = 0

    func bringForward() -> Bool {
        broughtForward += 1
        return true
    }
}
