// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SQLite3
@testable import LoonCore

/// An invented Arc folder, written in the shapes public readers of Arc's files describe (see docs/import.md):
/// two profiles, three spaces in both container-list forms, favorites in each profile, folders five deep, custom
/// titles, emoji and symbol icons, two splits in one space, Today tabs, an easel, an unknown kind, an archive, the
/// profiles' names and a small history. No real Arc data is read or copied.
struct ArcFolderFixture {
    /// Seconds since 2001, as Arc saves times.
    static let older = 790_000_000.0, newer = 790_100_000.0

    var spaces: [[String: Any]] = []
    var items: [[String: Any]] = []
    var topApps: [Any] = []
    var order: [String] = []
    var archive: [[String: Any]] = []
    var profileNames: [String: String] = ["Default": "Personal", "Profile 1": "Work"]
    /// Rows of each profile's history `urls` table: address, visits, typed, last visit (microseconds since 1601).
    var history: [String: [(String, Int, Int, Int)]] = [:]

    static var defaultProfile: [String: Any] { ["default": true] }
    static var workProfile: [String: Any] { ["custom": ["_0": ["directoryBasename": "Profile 1", "machineID": "M"]]] }

    static func tab(_ id: String, _ url: String, _ title: String, custom: String? = nil, active: Double = older,
                    parent: String) -> [String: Any] {
        var item: [String: Any] = ["id": id, "parentID": parent, "childrenIds": [String](), "createdAt": older,
                                   "data": ["tab": ["savedURL": url, "savedTitle": title, "timeLastActiveAt": active,
                                                    "savedMuteStatus": "allowAudio"]]]
        item["title"] = custom ?? NSNull()
        return item
    }

    static func folder(_ id: String, _ title: String, _ children: [String], parent: String) -> [String: Any] {
        ["id": id, "title": title, "parentID": parent, "childrenIds": children, "createdAt": older, "data": ["list": [String: Any]()]]
    }

    static func container(_ id: String, space: String, _ children: [String]) -> [String: Any] {
        ["id": id, "title": NSNull(), "childrenIds": children,
         "data": ["itemContainer": ["containerType": ["spaceItems": ["_0": space]]]]]
    }

    static func split(_ id: String, _ children: [String], widths: [Any]? = nil, parent: String) -> [String: Any] {
        var split: [String: Any] = ["layoutOrientation": "horizontal"]
        if let widths { split["itemWidthFactors"] = widths }
        return ["id": id, "title": NSNull(), "parentID": parent, "childrenIds": children, "data": ["splitView": split]]
    }

    /// The standard fixture.
    static func standard() -> ArcFolderFixture {
        var f = ArcFolderFixture()
        let red: [String: Any] = ["red": 1.2, "green": 0.5, "blue": -0.1, "alpha": 1, "colorSpace": "extendedSRGB"]
        f.spaces = [
            ["id": "S3", "title": "Clients", "profile": workProfile,
             "newContainerIDs": [["pinned": [String: Any]()], "S3-pin", ["unpinned": ["_0": ["shouldTabsBeAutoArchived": true]]], "S3-today"],
             "customInfo": ["iconType": ["emoji": 128_188]]],
            ["id": "S1", "title": "Home", "profile": defaultProfile,
             "newContainerIDs": [["pinned": [String: Any]()], "S1-pin", ["unpinned": [String: Any]()], "S1-today"],
             "containerIDs": ["pinned", "S1-pin", "unpinned", "S1-today"],
             "customInfo": ["iconType": ["emoji_v2": "🏠"],
                            "windowTheme": ["background": ["single": ["_0": ["style": ["color": ["_0": ["blendedSingleColor": ["_0": ["color": red]]]]]]]]]]],
            ["id": "S2", "title": "Reading", "profile": defaultProfile,
             "containerIDs": ["pinned", "S2-pin", "unpinned", "S2-today"], "customInfo": ["iconType": ["icon": "star"]]],
        ]
        f.order = ["S1", "S2", "S3"]
        f.items = [
            container("S1-pin", space: "S1", ["F1", "T1", "T-arc", "E1", "W1", "T-pass"]),
            folder("F1", "Projects", ["F2"], parent: "S1-pin"),
            folder("F2", "Loon", ["F3"], parent: "F1"),
            folder("F3", "Design", ["F4"], parent: "F2"),
            folder("F4", "Sidebar", ["F5"], parent: "F3"),
            folder("F5", "Rows", ["T-deep"], parent: "F4"),
            tab("T-deep", "https://deep.example.test/rows", "Row spacing"),
            tab("T1", "https://docs.example.test/start", "Getting started", custom: "Docs", parent: "S1-pin"),
            tab("T-arc", "arc://settings", "Settings", parent: "S1-pin"),
            ["id": "E1", "title": "Moodboard", "parentID": "S1-pin", "childrenIds": [String](),
             "data": ["easel": ["easelID": "X", "title": "Moodboard"]]],
            ["id": "W1", "title": NSNull(), "parentID": "S1-pin", "childrenIds": [String](), "data": ["welcomeToArc": [String: Any]()]],
            tab("T-pass", "https://user:secret@intranet.example.test/wiki", "Wiki", parent: "S1-pin"),

            container("S1-today", space: "S1", ["T2", "SPLIT-A", "SPLIT-B", "T3"]),
            tab("T2", "https://mail.example.test/inbox", "Inbox", active: newer + 50, parent: "S1-today"),
            split("SPLIT-A", ["TA1", "TA2"], parent: "S1-today"),
            tab("TA1", "https://a.example.test/1", "A one", active: older, parent: "SPLIT-A"),
            tab("TA2", "https://a.example.test/2", "A two", active: older, parent: "SPLIT-A"),
            split("SPLIT-B", ["TB1", "TB2", "TB3"], widths: ["TB1", 2.0, "TB2", 1.0, "TB3", 1.0], parent: "S1-today"),
            tab("TB1", "https://b.example.test/1", "B one", active: newer, parent: "SPLIT-B"),
            tab("TB2", "https://b.example.test/2", "B two", active: older, parent: "SPLIT-B"),
            tab("TB3", "https://b.example.test/3", "B three", active: older, parent: "SPLIT-B"),
            tab("T3", "https://calendar.example.test/week", "Week", parent: "S1-today"),

            container("S2-pin", space: "S2", ["T4"]),
            tab("T4", "https://news.example.test/a", "News", parent: "S2-pin"),
            container("S2-today", space: "S2", ["T5"]),
            tab("T5", "https://blog.example.test/post", "Post", parent: "S2-today"),

            container("S3-pin", space: "S3", ["F-acme"]),
            folder("F-acme", "Acme", ["T6"], parent: "S3-pin"),
            tab("T6", "https://acme.example.test/board", "Board", parent: "F-acme"),
            container("S3-today", space: "S3", []),

            ["id": "FAV-D", "childrenIds": ["TF1", "TF2"], "data": ["itemContainer": ["containerType": ["topApps": ["_0": defaultProfile]]]]],
            tab("TF1", "https://music.example.test/", "Music", parent: "FAV-D"),
            tab("TF2", "https://chat.example.test/", "Chat", parent: "FAV-D"),
            ["id": "FAV-W", "childrenIds": ["TF3"], "data": ["itemContainer": ["containerType": ["topApps": ["_0": workProfile]]]]],
            tab("TF3", "https://tracker.example.test/", "Tracker", parent: "FAV-W"),
        ]
        f.topApps = [defaultProfile, "FAV-D", workProfile, "FAV-W"]
        f.archive = [
            ["reason": "manual", "archivedAt": newer, "source": ["space": ["_0": "S1"]],
             "sidebarItem": tab("AR1", "https://old.example.test/closed", "Closed one", parent: "S1-today")],
            ["reason": "auto", "archivedAt": older, "source": ["space": ["_0": "S3"]],
             "sidebarItem": tab("AR2", "https://old.example.test/idle", "Idle one", parent: "S3-today")],
            ["reason": "auto", "archivedAt": older - 10, "source": ["littleArc": [String: Any]()],
             "sidebarItem": tab("AR3", "https://old.example.test/little", "Little one", parent: "X")],
            ["reason": "manual", "archivedAt": older - 20, "source": ["space": ["_0": "S1"]],
             "sidebarItem": tab("AR4", "file:///Users/someone/notes.txt", "Notes", parent: "S1-today")],
        ]
        // Chromium times: microseconds since 1601. 13_400_000_000_000_000 is in 2025.
        f.history = ["Default": [
            ("https://www.youtube.com/watch?v=1", 5, 2, 13_400_000_000_000_000),
            ("https://www.youtube.com/", 3, 1, 13_400_000_100_000_000),
            ("https://news.example.test/a", 1, 0, 13_399_000_000_000_000),
            ("chrome://settings", 9, 0, 13_399_000_000_000_000),
        ]]
        return f
    }

    static func tab(_ id: String, _ url: String, _ title: String, custom: String? = nil, active: Double = older) -> [String: Any] {
        tab(id, url, title, custom: custom, active: active, parent: "")
    }

    /// The sidebar file's bytes: ids and objects alternating in each list, as Arc saves them.
    func sidebarData() throws -> Data {
        func alternating(_ objects: [[String: Any]]) -> [Any] { objects.flatMap { [$0["id"] ?? "", $0] } }
        let root: [String: Any] = [
            "sidebar": ["containers": [["global": [String: Any]()],
                                       ["spaces": alternating(spaces), "items": alternating(items), "topAppsContainerIDs": topApps]]],
            "firebaseSyncState": ["syncData": ["orderedSpaceIDs": ["value": order]]],
            "version": 1,
        ]
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }

    /// Writes the folder at `root`.
    func write(to root: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "User Data"), withIntermediateDirectories: true)
        try sidebarData().write(to: root.appending(path: ArcSidebarImport.sidebarFile))
        let archived = archive.flatMap { entry -> [Any] in [((entry["sidebarItem"] as? [String: Any])?["id"] as? String) ?? "", entry] }
        try JSONSerialization.data(withJSONObject: ["items": archived, "version": 1]).write(to: root.appending(path: ArcSidebarImport.archiveFile))
        let cache = profileNames.mapValues { ["name": $0] }
        try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": cache]]).write(to: root.appending(path: ArcSidebarImport.localStateFile))
        for (profile, rows) in history {
            let folder = root.appending(path: "User Data/\(profile)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var db: OpaquePointer?
            guard sqlite3_open(folder.appending(path: "History").path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
            defer { sqlite3_close(db) }
            sqlite3_exec(db, "CREATE TABLE urls (id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR, visit_count INTEGER, typed_count INTEGER, last_visit_time INTEGER, hidden INTEGER)", nil, nil, nil)
            for (url, visits, typed, last) in rows {
                let escaped = url.replacingOccurrences(of: "'", with: "''")
                sqlite3_exec(db, "INSERT INTO urls (url, title, visit_count, typed_count, last_visit_time, hidden) VALUES ('\(escaped)', '', \(visits), \(typed), \(last), 0)", nil, nil, nil)
            }
        }
    }
}
