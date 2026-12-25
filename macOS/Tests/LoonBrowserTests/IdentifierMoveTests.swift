// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime
import XCTest
@testable import LoonBrowser

/// Plan for renaming Crescent to Loon, part 1: what WebKit and macOS keep under the app's earlier bundle identifier
/// (website data, HTTP storage, preferences with window frames and the App Icon choice) moves to the current one on
/// the renamed app's first launch, losing nothing; a stop after any step is finished by the next launch; data under
/// both identifiers is refused, untouched. Each test uses identifiers of its own, so the preferences it writes
/// through macOS (which keeps them under the account's real home) are no one else's, and removes them afterwards.
@MainActor
final class IdentifierMoveTests: XCTestCase {
    var home: URL!
    var move: IdentifierMove!
    let preferences = SystemPreferenceDomains()

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appending(path: "loon-identifier-\(UUID().uuidString)", directoryHint: .isDirectory)
        let suffix = "test-\(UUID().uuidString.lowercased())"
        move = IdentifierMove(earlier: "io.github.picturesuo.crs.\(suffix)", current: "io.github.picturesuo.loon.\(suffix)",
                              library: home.appending(path: "Library", directoryHint: .isDirectory))
    }

    override func tearDown() async throws {
        if let move { [move.earlier, move.current].forEach(preferences.removeDomain) }
        try? FileManager.default.removeItem(at: home)
    }

    var library: URL { move.library }
    func earlier(_ kind: String) -> URL { library.appending(path: "\(kind)/\(move.earlier)") }
    func current(_ kind: String) -> URL { library.appending(path: "\(kind)/\(move.current)") }
    var savedState: URL { library.appending(path: "Saved Application State/\(move.earlier).savedState") }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Every file under `root`, by its path inside it, with its bytes.
    func files(_ root: URL) throws -> [String: Data] {
        var found: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = enumerator?.nextObject() as? URL {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            found[String(url.path(percentEncoded: false).dropFirst(root.path(percentEncoded: false).count))] = try Data(contentsOf: url)
        }
        return found
    }

    /// What an earlier build leaves: a profile's cookies and site storage and an extension's storage in its WebKit
    /// folder, HTTP storage, preferences with a window frame and the App Icon choice, caches and saved window state.
    /// Returns the WebKit and HTTPStorages files.
    @discardableResult
    func seedEarlierBuild() throws -> (webKit: [String: Data], httpStorages: [String: Data]) {
        let profile = "0d5a3c9e-7b21-4f6a-9c1e-2b8d4a6f1e01"
        try write("cookie loon_site=kept", to: earlier("WebKit").appending(path: "WebsiteDataStore/\(profile)/Cookies/Cookies.binarycookies"))
        try write("localStorage loon=stored", to: earlier("WebKit").appending(path: "WebsiteDataStore/\(profile)/Origins/a/b/LocalStorage/localstorage.sqlite3"))
        try write("storage.local visits=1", to: earlier("WebKit").appending(path: "WebExtensions/\(profile)/ext/LocalStorage.db"))
        try write("hsts", to: earlier("HTTPStorages").appending(path: "httpstorages.sqlite"))
        try write("cache", to: earlier("Caches").appending(path: "Cache.db"))
        try write("windows", to: savedState.appending(path: "data.data"))
        preferences.setDomain(["NSWindow Frame LoomBrowserWindow": "40 60 1200 800 0 0 1512 949 ", AppIcon.Choice.key: "stargazer"],
                              named: move.earlier)
        return (try files(earlier("WebKit")), try files(earlier("HTTPStorages")))
    }

    func expectMoved(_ seeded: (webKit: [String: Data], httpStorages: [String: Data]), file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try files(current("WebKit")), seeded.webKit, "every WebKit file, byte for byte", file: file, line: line)
        XCTAssertEqual(try files(current("HTTPStorages")), seeded.httpStorages, file: file, line: line)
        for gone in [earlier("WebKit"), earlier("HTTPStorages"), earlier("Caches"), savedState] {
            XCTAssertFalse(exists(gone), "\(gone.lastPathComponent) is gone", file: file, line: line)
        }
        let moved = preferences.domain(move.current) ?? [:]
        XCTAssertEqual(moved["NSWindow Frame LoomBrowserWindow"] as? String, "40 60 1200 800 0 0 1512 949 ", file: file, line: line)
        XCTAssertEqual(moved[AppIcon.Choice.key] as? String, "stargazer", file: file, line: line)
        // A removed domain reads back as nil on macOS 26 and as an empty one on macOS 27.
        XCTAssertEqual(preferences.domain(move.earlier)?.count ?? 0, 0, "the earlier preferences are removed", file: file, line: line)
    }

    func testMovesWebsiteDataHTTPStorageAndPreferences() throws {
        let seeded = try seedEarlierBuild()
        try move.run(isRunning: { _ in false })
        try expectMoved(seeded)
    }

    /// A key the current build already saved is kept; the earlier build's other keys come over.
    func testKeepsWhatTheCurrentPreferencesAlreadyHold() throws {
        try seedEarlierBuild()
        preferences.setDomain([AppIcon.Choice.key: "winter"], named: move.current)
        try move.run(isRunning: { _ in false })
        let moved = preferences.domain(move.current) ?? [:]
        XCTAssertEqual(moved[AppIcon.Choice.key] as? String, "winter")
        XCTAssertEqual(moved["NSWindow Frame LoomBrowserWindow"] as? String, "40 60 1200 800 0 0 1512 949 ")
    }

    /// A stop after any step, as a crash there would leave it, is finished by the next launch with nothing lost.
    func testAStopAfterAnyStepIsFinishedNextTime() throws {
        for step in IdentifierMove.Step.allCases {
            try startOver()
            let seeded = try seedEarlierBuild()
            let stopped = CoreError.database(code: -1, message: "stopped")
            XCTAssertThrowsError(try move.run(isRunning: { _ in false }) { $0 == step ? stopped : nil }) {
                XCTAssertEqual($0 as? CoreError, stopped, "\(step)")
            }
            for kind in ["WebKit", "HTTPStorages"] {
                XCTAssertNotEqual(exists(earlier(kind)), exists(current(kind)), "\(kind) is under one name after \(step)")
            }
            try move.run(isRunning: { _ in false })
            try expectMoved(seeded)
        }
    }

    /// Starts a round of a looped test on a fresh home and fresh identifiers.
    private func startOver() throws {
        try? FileManager.default.removeItem(at: home)
        let suffix = "test-\(UUID().uuidString.lowercased())"
        [move.earlier, move.current].forEach(preferences.removeDomain)
        move = IdentifierMove(earlier: "io.github.picturesuo.crs.\(suffix)", current: "io.github.picturesuo.loon.\(suffix)",
                              library: home.appending(path: "Library", directoryHint: .isDirectory))
    }

    /// Website data under both identifiers is refused, naming both, before anything moves.
    func testRefusesWebsiteDataUnderBothIdentifiers() throws {
        try seedEarlierBuild()
        try write("cookie loon_site=newer", to: current("WebKit").appending(path: "WebsiteDataStore/x/Cookies/Cookies.binarycookies"))
        let before = try files(library)
        XCTAssertThrowsError(try move.run(isRunning: { _ in false })) { error in
            XCTAssertEqual(error as? CoreError, .conflictingAppData([earlier("WebKit").path(percentEncoded: false),
                                                                    current("WebKit").path(percentEncoded: false)]))
            let message = BrowserApplication.describe(error, context: .open)
            XCTAssertTrue(message.contains(earlier("WebKit").path(percentEncoded: false)) && message.contains(current("WebKit").path(percentEncoded: false)), message)
        }
        XCTAssertEqual(try files(library), before, "nothing moved or removed")
        XCTAssertEqual(preferences.domain(move.earlier)?.count, 2, "the earlier preferences stay")
    }

    /// A folder under the current identifier that holds no file, such as one a refused launch left, is replaced.
    func testTakesTheEarlierFolderOverAnEmptyCurrentOne() throws {
        let seeded = try seedEarlierBuild()
        try FileManager.default.createDirectory(at: current("WebKit").appending(path: "WebsiteDataStore"), withIntermediateDirectories: true)
        try move.run(isRunning: { _ in false })
        try expectMoved(seeded)
    }

    /// While a copy of the app under the earlier identifier runs, nothing moves; the launch waits for it to quit.
    func testWaitsForTheEarlierAppAndMovesNothingWhileItRuns() throws {
        let seeded = try seedEarlierBuild()
        let before = try files(library)
        XCTAssertThrowsError(try move.run(isRunning: { $0 == self.move.earlier })) {
            XCTAssertEqual($0 as? CoreError, .earlierAppRunning(move.earlier))
        }
        XCTAssertEqual(try files(library), before)
        XCTAssertFalse(move.waitForEarlierApp(limit: .milliseconds(300), isRunning: { _ in true }))
        var checks = 0
        XCTAssertTrue(move.waitForEarlierApp(limit: .seconds(5), isRunning: { _ in checks += 1; return checks < 3 }), "it quit while the launch waited")
        try move.run(isRunning: { _ in false })
        try expectMoved(seeded)
    }

    func testDoesNothingWithoutEarlierData() throws {
        try write("cookie", to: current("WebKit").appending(path: "WebsiteDataStore/x/Cookies/Cookies.binarycookies"))
        let before = try files(library)
        try move.run(isRunning: { _ in false })
        XCTAssertEqual(try files(library), before)
        XCTAssertNil(preferences.domain(move.current))
    }
}
