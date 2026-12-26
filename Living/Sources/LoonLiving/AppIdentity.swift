// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Which app this is, and so where it keeps everything. macOS and WebKit file preferences, cookies and site data
/// under the bundle identifier, and the library goes in a folder of that name too, so nothing it saves can land in
/// Loon's folders, and a new display name (`Living/App/Info.plist`, `CFBundleName`) moves no data.
struct AppIdentity: Equatable {
    static let bundleIdentifier = "io.github.picturesuo.loon-living"
    /// Ends the identifier of a throwaway copy, before its UUID (`scripts/check-living.sh`).
    static let checkSuffix = ".check-"

    let identifier: String
    /// A throwaway copy stays off the screen and out of the Dock.
    let isCheck: Bool

    /// Nil for every other identifier, Loon's included, and for a program outside an app bundle: its cookies would
    /// go to a folder this app does not own.
    init?(_ identifier: String?) {
        guard let identifier else { return nil }
        let prefix = Self.bundleIdentifier + Self.checkSuffix
        isCheck = identifier.hasPrefix(prefix) && UUID(uuidString: String(identifier.dropFirst(prefix.count))) != nil
        guard identifier == Self.bundleIdentifier || isCheck else { return nil }
        self.identifier = identifier
    }

    static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ProcessInfo.processInfo.processName
    }

    func library(home: URL) -> URL {
        home.appending(path: "Library/Application Support/\(identifier)/library.sqlite", directoryHint: .notDirectory)
    }
}
