// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
import Testing
@testable import LoonCore

/// The schema version this build writes: the last step of `Schema.migrations`.
let currentSchemaVersion = Schema.migrations.last!.version

/// A private directory for one test's database files, removed afterwards.
final class TempDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("loon-core-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    var database: URL { url.appendingPathComponent("loon.sqlite") }
}

/// A clock tests can advance.
final class TestClock {
    var now = Date(timeIntervalSinceReferenceDate: 700_000_000)
    func advance(_ seconds: TimeInterval) { now += seconds }
}

/// Raw SQLite access for arranging on-disk conditions the store must handle.
final class RawDatabase {
    var handle: OpaquePointer?

    init(_ url: URL) throws {
        guard sqlite3_open(url.path, &handle) == SQLITE_OK else { throw CoreError.database(code: 0, message: "open") }
    }

    deinit { sqlite3_close(handle) }

    @discardableResult
    func execute(_ sql: String) -> Int32 { sqlite3_exec(handle, sql, nil, nil, nil) }

    /// Takes a library written by this build back to how schemas 1 to 6 kept pinned items: each row names a space, here
    /// its profile's last selected one, and no row holds a layout for every space.
    static let keptPerSpace = """
        UPDATE nodes SET owner_id = (SELECT last_space_id FROM profiles WHERE profiles.id = nodes.owner_id) WHERE section = 'kept';
        DELETE FROM meta WHERE key = 'sidebar_layout';
        """

    /// Gives kept items back to spaces (`keptPerSpace`), removes schema 6 Boosts and rebuilds `profiles` as schemas 1 to 4 made it, without the engine column, for a test that needs a
    /// library from before engines. SQLite cannot drop a column its own check names. Returns SQLite's result.
    @discardableResult
    func removeWhatCameAfterHistory() -> Int32 {
        execute(Self.keptPerSpace + """
        DROP TABLE boosts;
        CREATE TABLE profiles_before (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, position INTEGER NOT NULL, last_space_id TEXT NOT NULL
        ) STRICT;
        INSERT INTO profiles_before SELECT id, name, position, last_space_id FROM profiles;
        DROP TABLE profiles;
        ALTER TABLE profiles_before RENAME TO profiles;
        """)
    }

    func scalar(_ sql: String) -> Int {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int64(statement, 0)) : -1
    }
}

func page(_ path: String) -> URL { URL(string: "https://example.test/\(path)")! }

func fileBytes(_ url: URL) throws -> Data { try Data(contentsOf: url) }

/// The database's rows and schema as SQL text, from the system `sqlite3` tool.
func logicalDump(_ url: URL) throws -> String {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    process.arguments = [url.path, ".dump"]
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

extension LoonStore {
    var space: SpaceID { state.selectedSpaceID }
    var profile: ProfileID { state.selectedSpace.profileID }

    @discardableResult
    func openTab(_ path: String, in container: Container? = nil, parent: NodeID? = nil, index: Int? = nil) throws -> NodeID {
        let id = NodeID()
        try perform(.openTab(id: id, url: page(path), title: path, at: Location(container ?? .temporary(space), parent: parent, index: index)))
        return id
    }

    @discardableResult
    func folder(_ title: String, in container: Container? = nil, parent: NodeID? = nil) throws -> NodeID {
        let id = NodeID()
        try perform(.createFolder(id: id, title: title, at: Location(container ?? .kept(profile), parent: parent)))
        return id
    }

    func titles(_ container: Container, parent: NodeID? = nil) -> [String] {
        state.children(of: container, parent: parent).map(\.displayTitle)
    }
}

/// Expects `body` to throw exactly `expected`.
func expectError<T>(_ expected: CoreError, sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws(CoreError) -> T) {
    do {
        _ = try body()
        Issue.record("expected \(expected), nothing thrown", sourceLocation: sourceLocation)
    } catch {
        #expect(error == expected, sourceLocation: sourceLocation)
    }
}
