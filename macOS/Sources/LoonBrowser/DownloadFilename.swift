// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Makes server-suggested download names safe to create inside a chosen directory.
public enum DownloadFilename {
    static let maxUTF8Length = 200

    /// Bidirectional overrides and isolates can make `gpj.exe` render as `exe.jpg`.
    static let bidiControls: Set<Unicode.Scalar> = Set(
        (0x202A...0x202E).compactMap(Unicode.Scalar.init) + (0x2066...0x2069).compactMap(Unicode.Scalar.init)
            + [Unicode.Scalar(0x200E)!, Unicode.Scalar(0x200F)!, Unicode.Scalar(0x061C)!]
    )

    /// Returns a single path component: no separators, no control or bidi characters,
    /// no leading dots (hidden files), and bounded length with the extension preserved.
    public static func sanitize(_ suggested: String?, fallback: String = "download") -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in (suggested ?? "").unicodeScalars {
            if scalar == "/" || scalar == "\\" || scalar == ":" {
                scalars.append("_")
            } else if scalar.properties.generalCategory == .control || bidiControls.contains(scalar)
                        || scalar.properties.generalCategory == .format {
                continue
            } else {
                scalars.append(scalar)
            }
        }
        // A leading dot would hide the file.
        var name = String(String(scalars).drop(while: { $0 == "." || $0.isWhitespace }))
        while let last = name.last, last == "." || last.isWhitespace { name.removeLast() }
        if name.isEmpty { name = fallback }
        return truncate(name)
    }

    static func truncate(_ name: String) -> String {
        guard name.utf8.count > maxUTF8Length else { return name }
        let ext = (name as NSString).pathExtension
        let keepExt = !ext.isEmpty && ext.utf8.count <= 16
        let suffix = keepExt ? "." + ext : ""
        var stem = keepExt ? String(name.dropLast(suffix.count)) : name
        while stem.utf8.count + suffix.utf8.count > maxUTF8Length { stem.removeLast() }
        return stem + suffix
    }

    /// Picks `name`, or `name (2)`, `name (3)` ... so an existing file is never replaced.
    public static func uniqueDestination(for name: String, in directory: URL,
                                         fileManager: FileManager = .default) -> URL {
        let candidate = directory.appending(path: name, directoryHint: .notDirectory)
        if !fileManager.fileExists(atPath: candidate.path(percentEncoded: false)) { return candidate }
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        var index = 2
        while true {
            let numbered = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let url = directory.appending(path: numbered, directoryHint: .notDirectory)
            if !fileManager.fileExists(atPath: url.path(percentEncoded: false)) { return url }
            index += 1
        }
    }
}
