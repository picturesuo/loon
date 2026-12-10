// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// These are storage identifiers, not product names. Both existing and new installations
/// keep the same library, writer lock, WebKit profile IDs and window defaults as Loom.
/// Only the two preexisting legacy eras need migration (see docs/macos.md).
enum StorageNames {
    /// The default library folder, relative to the home directory.
    static let libraryFolder = "Library/Application Support/Loom"
    /// The library database inside the library folder.
    static let database = "loom.sqlite"
    /// The saved frame of the browser window.
    static let browserWindowFrame = "LoomBrowserWindow"
    /// The saved frame of one web app's window.
    static func webAppWindowFrame(_ node: NodeID) -> String { "LoomApp-\(node.rawValue.uuidString)" }

    /// Names from before a rename. Only ever read, to move what they name to the names above.
    struct Legacy: Sendable {
        var libraryFolder: String
        var database: String
        var browserWindowFrame: String
        var webAppWindowFramePrefix: String

        func webAppWindowFrame(_ node: NodeID) -> String { webAppWindowFramePrefix + node.rawValue.uuidString }

        static let crest = Legacy(libraryFolder: "Library/Application Support/Crest", database: "crest.sqlite",
                                  browserWindowFrame: "CrestBrowserWindow", webAppWindowFramePrefix: "CrestApp-")
        static let crs = Legacy(libraryFolder: "Library/Application Support/CRS", database: "crs.sqlite",
                                browserWindowFrame: "CRSBrowserWindow", webAppWindowFramePrefix: "CRSApp-")
        /// Every earlier set of names, newest first.
        static let all = [crest, crs]

        /// The earlier libraries a launch moves: the default folders under `home`, or, with no
        /// home (a folder the person chose), only the earlier database names inside that folder.
        static func libraries(home: URL?) -> [LibraryRename.Era] {
            all.map { names in
                LibraryRename.Era(directory: home?.appending(path: names.libraryFolder, directoryHint: .isDirectory),
                                  database: names.database)
            }
        }
    }
}

extension NSWindow {
    /// Saves the window's frame under `name`. When `name` has none yet, the newest frame saved
    /// under one of the window's names from before a rename is taken over: saved under `name`
    /// first. The earlier names are then forgotten.
    func setFrameAutosaveName(_ name: String, replacing legacy: [String]) {
        if !setFrameUsingName(name), legacy.contains(where: { setFrameUsingName($0) }) { saveFrame(usingName: name) }
        setFrameAutosaveName(name)
        legacy.forEach { NSWindow.removeFrame(usingName: $0) }
    }
}
