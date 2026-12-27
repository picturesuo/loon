// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
import Foundation
import XCTest
@testable import LoonLiving

/// A separate app shares nothing with Loon: this one keeps its data only under its own name, whatever
/// identifier macOS gives it.
final class AppIdentityTests: XCTestCase {
    private let own = "io.github.picturesuo.loon-living"
    /// Loon's own names, from `StorageNames` in the macOS package: its identifiers and its library folders.
    private let loonIdentifiers = ["io.github.picturesuo.loon", "io.github.picturesuo.crs"]
    private let loonFolders = ["Loon", "Loom", "Crest", "CRS"]

    /// Every identifier one typed character away from this app's or Loon's, and Loon's check copies: only the app's
    /// own name and its check copies are let in.
    func testOnlyItsOwnIdentifierStarts() {
        let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        var tried = 0
        for base in [own] + loonIdentifiers {
            let characters = Array(base)
            var candidates: Set<String> = [base]
            for index in 0...characters.count {
                for letter in letters {
                    candidates.insert(String(characters[..<index] + [letter] + characters[index...]))
                    if index < characters.count {
                        candidates.insert(String(characters[..<index] + [letter] + characters[(index + 1)...]))
                    }
                }
                if index < characters.count { candidates.insert(String(characters[..<index] + characters[(index + 1)...])) }
            }
            for candidate in candidates {
                tried += 1
                XCTAssertEqual(AppIdentity(candidate) != nil, candidate == own, candidate)
            }
        }
        XCTAssertGreaterThan(tried, 10_000)
        let copy = "5f0c3a52-7c1e-4f0a-9a55-0d6b6a1f2e11"
        for refused in [nil, "", "com.apple.dt.xctest.tool", own + ".check-", own + ".check-1", own + ".test-" + copy]
            + loonIdentifiers.map({ $0 + ".check-" + copy }) {
            XCTAssertNil(AppIdentity(refused), refused ?? "nil")
        }
        XCTAssertEqual(AppIdentity(own + ".check-" + copy)?.isCheck, true)
        XCTAssertEqual(AppIdentity(own)?.isCheck, false)
    }

    func testTheLibraryIsInItsOwnFolder() throws {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        for identifier in [own, own + ".check-5F0C3A52-7C1E-4F0A-9A55-0D6B6A1F2E11"] {
            let library = try XCTUnwrap(AppIdentity(identifier)).library(home: home).path(percentEncoded: false)
            XCTAssertEqual(library, "/Users/someone/Library/Application Support/\(identifier)/library.sqlite")
            for folder in loonFolders {
                XCTAssertFalse(library.hasPrefix("/Users/someone/Library/Application Support/\(folder)/"))
            }
        }
    }

    /// The bundle names this app, and claims no web links, documents or updates, so macOS never offers it as a browser.
    func testTheBundleClaimsNothingOfLoons() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../App/Info.plist")
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, own)
        for key in ["CFBundleURLTypes", "CFBundleDocumentTypes", "UTExportedTypeDeclarations", "SUFeedURL"] {
            XCTAssertNil(info[key], key)
        }
    }
}
