// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Stable host-assigned identity of one installed extension within one profile.
///
/// It is also the extension's `runtime.id` and the host of its `webkit-extension://` base URL,
/// so storage and messaging stay attached to it across disable, enable and relaunch.
public struct ExtensionID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    static func generate() -> ExtensionID {
        ExtensionID(rawValue: UUID().uuidString.lowercased())
    }

    public var description: String { rawValue }
}

/// An explicit user decision for one permission or host match pattern.
public enum ExtensionPermissionDecision: Sendable, Equatable {
    case grant(expires: Date? = nil)
    case deny(expires: Date? = nil)
    /// Forget any decision; the permission is then neither granted nor denied.
    case reset
}

/// Where an installed extension was copied from, when another browser's own copy was brought over, so bringing
/// it over again can skip it or replace it with a newer version.
public struct ExtensionOrigin: Codable, Sendable, Hashable {
    /// The browser it came from, such as `"arc"`.
    public var browser: String
    /// That browser's id for it, such as Chrome's 32-letter extension id.
    public var id: String
    /// The manifest's `version` there.
    public var version: String

    public init(browser: String, id: String, version: String) {
        self.browser = browser
        self.id = id
        self.version = version
    }
}

/// A snapshot of one installed extension for the browser shell's lists and settings UI.
public struct InstalledExtension: Sendable, Equatable, Identifiable {
    public var id: ExtensionID
    public var displayName: String
    public var version: String
    public var installedAt: Date
    /// The user's setting. ``ExtensionHost/restore()`` loads every enabled extension.
    public var isEnabled: Bool
    /// Whether the extension is running in the engine right now.
    public var isLoaded: Bool
    /// Whether the user opted this extension into private windows. Off unless explicitly set.
    public var allowsPrivateBrowsing: Bool
    /// Whether the package came from a folder or a ZIP archive.
    public var sourceIsArchive: Bool
    /// Why the last enable or restore attempt failed, if it did. Also set while the extension is
    /// loaded when its background content failed or did not start in time.
    public var loadError: String?
    /// Set when it was brought over from another browser rather than chosen by the person.
    public var origin: ExtensionOrigin?
}

struct StoredDecision: Codable, Equatable {
    var granted: Bool
    var expires: Date?
}

struct ExtensionRecord: Codable, Equatable {
    var id: ExtensionID
    var directoryName: String
    var sourceKind: ExtensionPackageImporter.SourceKind
    var displayName: String
    var version: String
    var installedAt: Date
    var isEnabled: Bool
    var allowsPrivateBrowsing: Bool
    var permissions: [String: StoredDecision]
    var hostPatterns: [String: StoredDecision]
    /// Absent in lists saved before extensions could be brought over.
    var origin: ExtensionOrigin?
    /// In a Chromium profile, Chromium's own id for the extension once it was loaded there. Chromium derives an
    /// unpacked extension's id from its folder's path, so it is known only after the first load.
    var chromiumID: String?
    /// In a Chromium profile, true when the package was replaced since Chromium last loaded it. The next turn-on
    /// loads it again into the same folder, so Chromium keeps its id and the extension's storage.
    var loadsNewFiles: Bool?
}

/// The per-profile install list, kept as one small JSON file written atomically.
struct ExtensionStateFile {
    private struct Contents: Codable {
        var formatVersion = 1
        var extensions: [ExtensionRecord]
    }

    let url: URL

    func load() throws -> [ExtensionRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let contents = try decoder.decode(Contents.self, from: Data(contentsOf: url))
        return contents.extensions
    }

    func save(_ records: [ExtensionRecord]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Contents(extensions: records)).write(to: url, options: .atomic)
    }
}
