// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import SQLite3
import XCTest
@testable import LoonBrowser

/// A library that cannot be opened is reported as exactly that, and the file is left as it was.
/// Driven through the real launch path (`AppDelegate.openLibrary`) with the error window unshown.
@MainActor
final class LibraryOpenFailureTests: XCTestCase {
    var dataDirectory: URL!
    var database: URL { dataDirectory.appending(path: StorageNames.database) }

    override func setUp() async throws {
        try await super.setUp()
        NSApplication.shared.setActivationPolicy(.prohibited)
        dataDirectory = FileManager.default.temporaryDirectory
            .appending(path: "loon-open-failure-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dataDirectory)
    }

    private func launch() -> AppDelegate {
        var options = LaunchOptions.defaults(home: dataDirectory)
        options.dataDirectory = dataDirectory
        let delegate = AppDelegate(options: options)
        delegate.ordersErrorWindowFront = false
        delegate.openLibrary()
        XCTAssertFalse(delegate.errorWindow?.isVisible ?? false, "the error window is never ordered on screen")
        XCTAssertFalse(NSApp.isActive)
        return delegate
    }

    private func message(of delegate: AppDelegate) throws -> String {
        let view = try XCTUnwrap(delegate.errorWindow?.contentView as? LibraryErrorView)
        return view.messageLabel.stringValue
    }

    /// Draws the error view offscreen; set LOON_OPEN_FAILURE_PNG to keep the image.
    private func renderErrorView(of delegate: AppDelegate) throws {
        guard let path = ProcessInfo.processInfo.environment["LOON_OPEN_FAILURE_PNG"] else { return }
        let view = try XCTUnwrap(delegate.errorWindow?.contentView as? LibraryErrorView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(filePath: path))
    }

    private func assertOpenFailure(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(text.contains("couldn’t read the library") || text.contains("isn’t a Loon library")
                      || text.contains("The library is damaged"), text, file: file, line: line)
        XCTAssertFalse(text.contains("save that change"), text, file: file, line: line)
        XCTAssertFalse(text.contains("Nothing was changed"), text, file: file, line: line)
        XCTAssertFalse(text.localizedCaseInsensitiveContains("try again"), text, file: file, line: line)
        XCTAssertTrue(text.contains("has not repaired, changed or removed"), text, file: file, line: line)
    }

    func testGarbageLibraryIsReportedAsAnOpenFailureAndLeftUntouched() throws {
        let junk = Data(repeating: 0x5A, count: 8192)
        try junk.write(to: database)
        let delegate = launch()
        XCTAssertNil(delegate.browser)
        assertOpenFailure(try message(of: delegate))
        XCTAssertEqual(try Data(contentsOf: database), junk)
        try renderErrorView(of: delegate)
        delegate.errorWindow?.close()
    }

    func testTruncatedLibraryIsReportedAsAnOpenFailureAndLeftUntouched() throws {
        let valid = try seededLibrary()
        let truncated = valid.prefix(valid.count / 2 + 100)
        try Data(truncated).write(to: database)
        let delegate = launch()
        XCTAssertNil(delegate.browser)
        assertOpenFailure(try message(of: delegate))
        XCTAssertEqual(try Data(contentsOf: database), Data(truncated))
        delegate.errorWindow?.close()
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
        delegate.errorWindow?.close()
    }

    /// An upgrade first copies the library to `Backups`; when that copy cannot be written (here the folder is
    /// read-only) the library is not upgraded, and the window names the copy.
    func testAFailedCopyBeforeAnUpgradeIsReportedAndTheLibraryIsNotUpgraded() throws {
        _ = try seededLibrary()
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path(percentEncoded: false), &handle), SQLITE_OK)
        // The library the build before site memory wrote: today's without the tables schemas 3 and 4 add and the
        // profiles' engine column schema 5 adds, which SQLite cannot drop because its own check names it.
        XCTAssertEqual(sqlite3_exec(handle, """
            DROP TABLE site_visits; DROP TABLE history_visits;
            CREATE TABLE profiles_before (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, position INTEGER NOT NULL, last_space_id TEXT NOT NULL
            ) STRICT;
            INSERT INTO profiles_before SELECT id, name, position, last_space_id FROM profiles;
            DROP TABLE profiles;
            ALTER TABLE profiles_before RENAME TO profiles;
            PRAGMA user_version = 2;
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        let backups = dataDirectory.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: backups.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: backups.path(percentEncoded: false)) }
        let before = try Data(contentsOf: database)
        // A library that opened here would make `launch()` show a browser window on screen.
        guard (try? LoonStore(url: database)) == nil else { return XCTFail("the library opened without its copy") }

        let delegate = launch()
        XCTAssertNil(delegate.browser)
        let text = try message(of: delegate)
        XCTAssertTrue(text.hasPrefix("Loon couldn’t save a copy of the library to Backups/loom-v2-"), text)
        XCTAssertTrue(text.contains(".sqlite in its folder (Permission denied), so it didn’t upgrade the library for this version of Loon."), text)
        XCTAssertTrue(text.contains("has not repaired, changed or removed"), text)
        XCTAssertEqual(try Data(contentsOf: database), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backups.path(percentEncoded: false)), [])
        try renderErrorView(of: delegate)
        delegate.errorWindow?.close()
    }

    func testFailedEditsKeepTheSaveChangeWording() {
        let error = CoreError.database(code: SQLITE_IOERR, message: "disk I/O error")
        let edit = BrowserApplication.describe(error)
        XCTAssertEqual(edit, "Loon couldn’t save that change (disk I/O error). Nothing was changed; try again.")
        XCTAssertEqual(BrowserApplication.describe(error, context: .edit), edit)
        let open = BrowserApplication.describe(error, context: .open)
        XCTAssertEqual(open, "Loon couldn’t read the library file (disk I/O error).")
    }

    /// A real library file, written and closed by the core store.
    private func seededLibrary() throws -> Data {
        let store = try LoonStore(url: database)
        store.close()
        return try Data(contentsOf: database)
    }
}
