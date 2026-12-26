// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Where Loon keeps what it saves, and the names it kept it under before (see "Compatibility identifiers" in
/// docs/macos.md). A launch moves what it finds under an earlier name to the current one before using it.
enum StorageNames {
    /// The default library folder, relative to the home directory.
    static let libraryFolder = "Library/Application Support/Loon"
    /// The library database inside the library folder.
    static let database = "loon.sqlite"
    /// The folder inside the library folder that keeps each profile's own files in a folder named by its id.
    static let profiles = "Profiles"
    /// The saved frame of the browser window.
    static let browserWindowFrame = "LoonBrowserWindow"
    /// The saved frame of one web app's window.
    static func webAppWindowFrame(_ node: NodeID) -> String { "LoonApp-\(node.rawValue.uuidString)" }

    /// The app's bundle identifier (`macOS/App/Info.plist`), which names its WebKit data and its preferences.
    static let bundleIdentifier = "io.github.picturesuo.loon"
    /// The bundle identifier Loon had before it, under which an earlier build left WebKit data and preferences.
    static let earlierBundleIdentifier = "io.github.picturesuo.crs"

    /// The identifier an earlier build of the app running as `identifier` had: the earlier bundle identifier for
    /// the app's own, and for a copy named after it (`<identifier>.check-<uuid>`, which `scripts/background-check.sh`
    /// and the packaged tests make) the same name after the earlier one. Nil for any other identifier, such as
    /// a test runner's, so no other program ever moves the app's data.
    static func earlierIdentifier(of identifier: String?) -> String? {
        guard let identifier else { return nil }
        // LaunchServices compares bundle identifiers without case.
        let lower = identifier.lowercased()
        if lower == bundleIdentifier { return earlierBundleIdentifier }
        guard lower.hasPrefix(bundleIdentifier + ".") else { return nil }
        return earlierBundleIdentifier + identifier.dropFirst(bundleIdentifier.count)
    }

    /// Names from before a rename. Only ever read, to move what they name to the names above.
    struct Legacy: Sendable {
        var libraryFolder: String
        var database: String
        var browserWindowFrame: String
        var webAppWindowFramePrefix: String

        func webAppWindowFrame(_ node: NodeID) -> String { webAppWindowFramePrefix + node.rawValue.uuidString }

        static let loom = Legacy(libraryFolder: "Library/Application Support/Loom", database: "loom.sqlite",
                                 browserWindowFrame: "LoomBrowserWindow", webAppWindowFramePrefix: "LoomApp-")
        static let crest = Legacy(libraryFolder: "Library/Application Support/Crest", database: "crest.sqlite",
                                  browserWindowFrame: "CrestBrowserWindow", webAppWindowFramePrefix: "CrestApp-")
        static let crs = Legacy(libraryFolder: "Library/Application Support/CRS", database: "crs.sqlite",
                                browserWindowFrame: "CRSBrowserWindow", webAppWindowFramePrefix: "CRSApp-")
        /// Every earlier set of names, newest first.
        static let all = [loom, crest, crs]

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
