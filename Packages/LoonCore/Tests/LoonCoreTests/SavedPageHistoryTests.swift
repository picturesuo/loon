// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// The brief: text typed or sent in a form, a password included, is never saved in the library file or its backup
/// copies, and what an earlier build saved is cleared without touching tabs, spaces or folders.
@MainActor
@Suite struct SavedPageHistoryTests {
    let dir: TempDirectory
    var backups: URL { dir.url.appendingPathComponent("Backups") }

    init() throws { dir = try TempDirectory() }

    /// The form texts `bytes` holds, as a sent form's bytes or a field's UTF-16.
    func formTexts(in bytes: Data) -> [String] {
        Recording.formTexts.filter { text in
            [Data(text.utf8), text.data(using: .utf16LittleEndian)!].contains { bytes.range(of: $0) != nil }
        }
    }

    func pages(of history: Data) throws -> [[String]] {
        let state = try #require(try PropertyListSerialization.propertyList(from: history.dropFirst(4), format: nil) as? [String: Any])
        let list = try #require(state["SessionHistory"] as? [String: Any])
        #expect(list["SessionHistoryCurrentIndex"] as? Int == 2, "the page shown")
        return try #require(list["SessionHistoryEntries"] as? [[String: Any]]).map {
            [$0["SessionHistoryEntryURL"] as? String ?? "", $0["SessionHistoryEntryTitle"] as? String ?? ""]
        }
    }

    @Test func aRecordedHistoryKeepsItsPagesAndLosesItsFormText() throws {
        #expect(formTexts(in: Recording.history) == Recording.formTexts, "WebKit's own state holds all of it")
        let clean = try #require(SavedPageHistory.withoutFormText(Recording.history))
        #expect(formTexts(in: clean) == [])
        #expect(try pages(of: clean) == Recording.pages)
    }

    /// The ask: "A Loon tab that went to sleep comes back at the exact place the person was reading." A shrunk page
    /// comes back at the zoom its scroll was recorded in, so each entry's fit is kept with the history, Back and Forward
    /// pages' too, and is kept again when the history is cleaned a second
    /// time, as an upgrade does.
    @Test func eachShrunkPagesFitIsKeptWithItsHistory() throws {
        let back = SavedPageHistory.Fit(zoom: 0.9276, needed: 1188), current = SavedPageHistory.Fit(zoom: 0.9613, needed: 1188)
        let saved = try #require(SavedPageHistory.withoutFormText(Recording.history, fits: [0: back, 2: current]))
        #expect(SavedPageHistory.fits(of: saved) == [0: back, 2: current])
        #expect(SavedPageHistory.fit(of: saved) == current, "the page shown is the third")
        #expect(try pages(of: saved) == Recording.pages)
        #expect(SavedPageHistory.fits(of: try #require(SavedPageHistory.withoutFormText(saved))) == [0: back, 2: current])
        #expect(SavedPageHistory.fits(of: try #require(SavedPageHistory.withoutFormText(Recording.history))) == [:])
    }

    /// A history saved by the build before, with only the current page's fit, still opens that page at it.
    @Test func aHistorySavedWithOnlyTheCurrentPagesFitKeepsIt() throws {
        let state = try #require(try PropertyListSerialization.propertyList(
            from: Recording.history.dropFirst(4), options: .mutableContainers, format: nil) as? NSMutableDictionary)
        state["LoonFitZoom"] = 0.9276
        state["LoonFitNeeded"] = 1188.0
        let old = Recording.history.prefix(4) + (try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0))
        let fit = SavedPageHistory.Fit(zoom: 0.9276, needed: 1188)
        #expect(SavedPageHistory.fits(of: old) == [2: fit])
        #expect(SavedPageHistory.fits(of: try #require(SavedPageHistory.withoutFormText(old))) == [2: fit])
    }

    /// What cannot be read whole cannot be checked, so none of it is saved.
    @Test func aHistoryThatCannotBeReadWholeIsNotSaved() throws {
        for count in stride(from: 0, to: Recording.history.count, by: 7) {
            #expect(SavedPageHistory.withoutFormText(Recording.history.prefix(count)) == nil, "cut at \(count)")
        }
        // The first page's record, cut short inside an otherwise whole history.
        let state = try #require(try PropertyListSerialization.propertyList(
            from: Recording.history.dropFirst(4), options: .mutableContainersAndLeaves, format: nil) as? NSMutableDictionary)
        let entry = try #require((state.value(forKeyPath: "SessionHistory.SessionHistoryEntries") as? [NSMutableDictionary])?.first)
        let record = try #require(entry["SessionHistoryEntryData"] as? Data)
        for count in stride(from: 0, to: record.count, by: 5) {
            entry["SessionHistoryEntryData"] = Data(record.prefix(count))
            let list = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
            #expect(SavedPageHistory.withoutFormText(Recording.history.prefix(4) + list) == nil, "record cut at \(count)")
        }
    }

    @Test func anUpgradeClearsFormTextFromTheLibraryAndItsCopiesAndNothingElse() throws {
        let old = try LoonStore(url: dir.database, clock: Date.init, migrations: Array(Schema.migrations.prefix(7)),
                                busyTimeoutMilliseconds: 100)
        let folder = try old.folder("Bank", in: .kept(old.profile))
        let kept = try old.openTab("account", in: .kept(old.profile), parent: folder)
        let archived = try old.openTab("shop"), unreadable = try old.openTab("other")
        try old.perform(.createProfile(name: "Work", firstSpaceName: "Projects"))
        for id in [kept, archived] { try old.setSessionState(Recording.history, for: id) }
        try old.setSessionState(Data("not a history".utf8), for: unreadable)
        try old.perform(.closeTab(archived))
        let saved = old.state
        old.close()

        // Yesterday's copy, as the earlier build made it: every page history in it.
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let earlier = backups.appendingPathComponent("loon-daily-2025-01-05.sqlite")
        #expect(try RawDatabase(dir.database).execute("VACUUM INTO '\(earlier.path)'") == 0)
        let earlierSaved = Date(timeIntervalSinceReferenceDate: 757_785_600)
        try FileManager.default.setAttributes([.modificationDate: earlierSaved], ofItemAtPath: earlier.path)
        #expect(formTexts(in: try fileBytes(earlier)) == Recording.formTexts)
        #expect(formTexts(in: try fileBytes(dir.database) + fileBytes(URL(fileURLWithPath: dir.database.path + "-wal")))
                == Recording.formTexts)

        let store = try LoonStore(url: dir.database)
        #expect(store.state == saved, "every profile, space, folder, tab and archived tab")
        for id in [kept, archived] {
            #expect(try pages(of: try #require(try store.sessionState(for: id))) == Recording.pages, "back and forward history stays")
        }
        #expect(try store.sessionState(for: unreadable) == nil)
        for file in try FileManager.default.contentsOfDirectory(at: dir.url, includingPropertiesForKeys: nil) where file != backups {
            guard !file.hasDirectoryPath else { continue }
            #expect(formTexts(in: try fileBytes(file)) == [], "\(file.lastPathComponent)")
        }

        // A library set aside is offered beside the copies, but is no copy to write again.
        let setAside = dir.url.appendingPathComponent("loon-damaged-2025-01-04.sqlite"), whole = try fileBytes(earlier)
        try whole.write(to: setAside)

        try #require(store.dailyBackup()).make()
        store.close()
        #expect(try fileBytes(setAside) == whole, "a library set aside stays as it was")
        let copies = LibraryBackup.copies(of: dir.database).filter { $0.file.lastPathComponent != setAside.lastPathComponent }
        #expect(copies.count == 3, "the earlier copy, the one before the upgrade and today's")
        for copy in copies {
            #expect(formTexts(in: try fileBytes(copy.file)) == [], "\(copy.file.lastPathComponent)")
            let raw = try RawDatabase(copy.file)
            #expect(raw.scalar("SELECT count(*) FROM nodes") == saved.nodes.count && raw.scalar("SELECT count(*) FROM archive") == 1)
        }
        #expect(copies.first { $0.file.lastPathComponent == earlier.lastPathComponent }?.saved == earlierSaved,
                "a copy keeps its time, by which the newest is offered")
    }
}

/// What `WKWebView.interactionState` gave on macOS 26.6.2 for a made-up shop: a sign-in form, typed into and reloaded,
/// then sent by POST; the page that answered it; and an address its script pushed with a draft as its state. The
/// sign-in page holds a frame.
private enum Recording {
    static let formTexts = ["robin-made-up-name", "robin-made-up-again", "made-up-Passw0rd-7391", "made-up draft kept by a script"]
    static let pages = [["shop://made-up.example/sign-in", "Sign in"], ["shop://made-up.example/signed-in", "/signed-in"],
                        ["shop://made-up.example/account", "/signed-in"]]
    static let history = Data(base64Encoded: """
        AAAAAmJwbGlzdDAw0wECAwQFBl5SZW5kZXJUcmVlU2l6ZV5Jc0FwcEluaXRpYXRlZF5TZXNzaW9uSGlzdG9yeRAECdMHCAkKISJfEBVTZXNzaW9u
        SGlzdG9yeUVudHJpZXNfEBpTZXNzaW9uSGlzdG9yeUN1cnJlbnRJbmRleF8QFVNlc3Npb25IaXN0b3J5VmVyc2lvbqMLFhzVDA0ODxAREhMUFV8Q
        F1Nlc3Npb25IaXN0b3J5RW50cnlEYXRhXxAYU2Vzc2lvbkhpc3RvcnlFbnRyeVRpdGxlXxAyU2Vzc2lvbkhpc3RvcnlFbnRyeVNob3VsZE9wZW5F
        eHRlcm5hbFVSTHNQb2xpY3lLZXlfEBZTZXNzaW9uSGlzdG9yeUVudHJ5VVJMXxAeU2Vzc2lvbkhpc3RvcnlFbnRyeU9yaWdpbmFsVVJMTxECmAAA
        AAAAAAAAAgAAAAAAAAABAAAAAAAAABsAAAAAAAAANgAAAAAAAABzAGgAbwBwADoALwAvAG0AYQBkAGUALQB1AHAALgBlAHgAYQBtAHAAbABlAC8A
        bgBvAHQAZQAAABsAAAAAAAAANgAAAAAAAABzAGgAbwBwADoALwAvAG0AYQBkAGUALQB1AHAALgBlAHgAYQBtAHAAbABlAC8AbgBvAHQAZQAAAAAA
        AAAAAAAAcOjcjWNjBgAAAAAAAAAAAP////8AAAAAb+jcjWNjBgD/////AAAAAAAAAAAAAAAAAAAAAAUAAAAKAAAAAAAAAGkAbgBuAGUAcgAAAAAA
        AABo6NyNY2MGAAcAAAAAAAAAMAAAAAAAAABgAAAAAAAAAAoADQA/ACUAIABXAGUAYgBLAGkAdAAgAHMAZQByAGkAYQBsAGkAegBlAGQAIABmAG8A
        cgBtACAAcwB0AGEAdABlACAAdgBlAHIAcwBpAG8AbgAgADgAIAAKAA0APQAmACsAAAAAAAAAVgAAAAAAAABzAGgAbwBwADoALwAvAG0AYQBkAGUA
        LQB1AHAALgBlAHgAYQBtAHAAbABlAC8AcwBpAGcAbgBlAGQALQBpAG4AIABbAG4AYQBtAGUAIABdACAAIwAwAAAAAQAAAAAAAAACAAAAAAAAADEA
        AAAEAAAACAAAAAAAAABuAGEAbQBlAAQAAAAAAAAACAAAAAAAAAB0AGUAeAB0AAEAAAAAAAAAAgAAAAAAAAAxAAAAEgAAACQAAAAAAAAAcgBvAGIA
        aQBuAC0AbQBhAGQAZQAtAHUAcAAtAG4AYQBtAGUA/////wAAAAAAAAAAZ+jcjWNjBgD/////AAAAAAAAAAAAAIA/AAAAAP////9XU2lnbiBpbhAB
        XxAec2hvcDovL21hZGUtdXAuZXhhbXBsZS9zaWduLWluXxAec2hvcDovL21hZGUtdXAuZXhhbXBsZS9zaWduLWlu1QwNDg8QFxgZGhtPEQEAAAAA
        AAAAAAACAAAAAAAAAAAAAAAAAAAAdOjcjWNjBgAAAAAAAAAAACEAAAAAAAAAQgAAAAAAAABhAHAAcABsAGkAYwBhAHQAaQBvAG4ALwB4AC0AdwB3
        AHcALQBmAG8AcgBtAC0AdQByAGwAZQBuAGMAbwBkAGUAZAABAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAA1AAAAAAAAAG5hbWU9cm9iaW4t
        bWFkZS11cC1hZ2FpbiZzZWNyZXQ9bWFkZS11cC1QYXNzdzByZC03MzkxAAAAAAAAAAAAAABz6NyNY2MGAP////8AAAAAAAAAAAAAgD8AAAAA////
        /1ovc2lnbmVkLWluEAJfECBzaG9wOi8vbWFkZS11cC5leGFtcGxlL3NpZ25lZC1pbl8QIHNob3A6Ly9tYWRlLXVwLmV4YW1wbGUvc2lnbmVkLWlu
        1QwNDg8QHR4ZHyBPEQFEAAAAAAAAAAACAAAAAAAAAAAAAAAAAAAAdOjcjWNjBgAAAAAAAAAAACEAAAAAAAAAQgAAAAAAAABhAHAAcABsAGkAYwBh
        AHQAaQBvAG4ALwB4AC0AdwB3AHcALQBmAG8AcgBtAC0AdQByAGwAZQBuAGMAbwBkAGUAZAABAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAA1
        AAAAAAAAAG5hbWU9cm9iaW4tbWFkZS11cC1hZ2FpbiZzZWNyZXQ9bWFkZS11cC1QYXNzdzByZC03MzkxAAAAAAAAAAAAAAB16NyNY2MGAP////8A
        AAAAvAIAAAAAgD8BAAAAAAAAADUAAAAAAAAADwAAAAIFAACAZHJhZnQQHgAAgG1hZGUtdXAgZHJhZnQga2VwdCBieSBhIHNjcmlwdP////8AAAD/
        ////Wi9zaWduZWQtaW5fEB5zaG9wOi8vbWFkZS11cC5leGFtcGxlL2FjY291bnRfEB5zaG9wOi8vbWFkZS11cC5leGFtcGxlL2FjY291bnQQAhAB
        AAgADwAeAC0APAA+AD8ARgBeAHsAkwCXAKIAvADXAQwBJQFGA+ID6gPsBA0ELgQ5BT0FSAVKBW0FkAWbBuMG7gcPBzAHMgAAAAAAAAIBAAAAAAAA
        ACMAAAAAAAAAAAAAAAAAAAc0
        """, options: .ignoreUnknownCharacters)!
}
