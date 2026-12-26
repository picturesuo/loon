// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import LoonCore

/// Import from Arc also finds the extensions in each Arc profile, so a switcher's password manager, blocker and
/// tools come along (the one-click import of existing Arc workflows, with Arc's extensions as an approved part of
/// it). Every extension folder here is invented, laid out as Chromium keeps them, and every read goes through
/// the import's file access, which fails the test if it reaches outside the fixture.
@Suite struct ArcExtensionsImportTests {
    let dir: TempDirectory
    let arc: URL
    let reads = ArcSidebarImportTests.ReadLog()

    init() throws {
        dir = try TempDirectory()
        arc = dir.url.appending(path: "Arc", directoryHint: .isDirectory)
    }

    static let password = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    static let blocker = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    static let notes = "cccccccccccccccccccccccccccccccc"
    static let broken = "dddddddddddddddddddddddddddddddd"
    static let bridge = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"

    /// The fixture's access, which records every path and refuses any outside `arc` or inside the real Arc folder.
    var access: ArcSidebarImport.FileAccess {
        let root = arc.standardizedFileURL.path(percentEncoded: false)
        let real = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Arc").standardizedFileURL.path(percentEncoded: false)
        let log = reads
        @Sendable func check(_ url: URL) throws {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            log.add(url)
            if path.hasPrefix(real) || !path.hasPrefix(root) {
                Issue.record("the import reached outside the fixture: \(path)")
                throw CocoaError(.fileReadNoPermission)
            }
        }
        let disk = ArcSidebarImport.FileAccess.disk
        return .init(size: { try check($0); return try disk.size($0) },
                     contents: { try check($0); return try disk.contents($0) },
                     copy: { try check($0); try disk.copy($0, $1) },
                     list: { try check($0); return try disk.list($0) })
    }

    func write(_ path: String, _ text: String) throws {
        let url = arc.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func folder(_ profile: String, _ id: String, _ version: String) -> String { "User Data/\(profile)/Extensions/\(id)/\(version)" }

    /// Two profiles as Arc leaves them: a manifest v3 password manager with a service worker and its Web Store
    /// signing data, a manifest v2 blocker with a background page in two versions, a `__MSG_` named one, one whose
    /// only version's manifest is broken, and in the second profile one asking for native messaging.
    func writeProfiles() throws {
        let password = folder("Default", Self.password, "4.2.0_0")
        try write("\(password)/manifest.json", #"{"manifest_version":3,"name":"Vault Keeper","version":"4.2.0","background":{"service_worker":"worker.js"},"permissions":["storage","offscreen"],"host_permissions":["<all_urls>"],"update_url":"https://clients2.google.com/service/update2/crx"}"#)
        try write("\(password)/worker.js", "chrome.runtime.onInstalled.addListener(() => {});")
        try write("\(password)/_metadata/verified_contents.json", #"[{"signed_content":{}}]"#)
        for (version, page) in [("1.9.0_0", "old.html"), ("1.10.0_0", "background.html")] {
            let blocker = folder("Default", Self.blocker, version)
            try write("\(blocker)/manifest.json", #"{"manifest_version":2,"name":"Quiet Pages","version":"\#(version.dropLast(2))","background":{"page":"\#(page)"},"permissions":["webRequest","<all_urls>"]}"#)
            try write("\(blocker)/\(page)", "<script src=bg.js></script>")
        }
        let notes = folder("Default", Self.notes, "2.0_0")
        try write("\(notes)/manifest.json", #"{"manifest_version":3,"name":"__MSG_extName__","default_locale":"de","version":"2.0","action":{"default_popup":"popup.html"}}"#)
        try write("\(notes)/_locales/de/messages.json", #"{"EXTNAME":{"message":"Notizblock"}}"#)
        try write("\(notes)/_locales/en/messages.json", #"{"extName":{"message":"Notepad"}}"#)
        try write("\(notes)/popup.html", "<p>notes</p>")
        try write("\(folder("Default", Self.broken, "1.0_0"))/manifest.json", #"{"manifest_version":3,"name":"Half"#)
        try write("User Data/Default/Extensions/Temp/scratch/manifest.json", #"{"manifest_version":3,"name":"Installing","version":"1"}"#)
        let bridge = folder("Profile 1", Self.bridge, "0.3_0")
        try write("\(bridge)/manifest.json", #"{"manifest_version":3,"name":"App Bridge","version":"0.3","permissions":["nativeMessaging"]}"#)
    }

    let profiles: [ArcSidebarImport.ArcProfile] = [.default, .custom(directory: "Profile 1")]

    @Test func eachProfilesExtensionsAreFoundWithTheirNewestVersionAndName() throws {
        try writeProfiles()
        let scan = ArcExtensionsImport.scan(folder: arc, profiles: profiles, access: access)
        let rows = scan.found.map { "\($0.profile.directory) \($0.name) \($0.version) \($0.olderVersions) \($0.chromeOnly.map(\.rawValue))" }
        #expect(rows == [
            "Default Notizblock 2.0 0 []",
            "Default Quiet Pages 1.10.0 1 []",
            "Default Vault Keeper 4.2.0 0 [\"signingData\", \"storeUpdates\"]",
            "Profile 1 App Bridge 0.3 0 [\"nativeMessaging\"]",
        ])
        #expect(scan.found.first { $0.id == Self.blocker }?.path == folder("Default", Self.blocker, "1.10.0_0"),
                "1.10 is newer than 1.9 though it sorts first as text")
        #expect(scan.unreadable == [.init(profile: .default, id: Self.broken)])
        #expect(!scan.found.contains { $0.name == "Installing" }, "Chromium's Temp folder holds no installed extension")
    }

    @Test func aProfileWithoutExtensionsOrOutsideTheImportIsNotRead() throws {
        try writeProfiles()
        let scan = ArcExtensionsImport.scan(folder: arc, profiles: [.custom(directory: "Profile 2")], access: access)
        #expect(scan == .init())
        #expect(!reads.all.contains { $0.contains("/Default/") || $0.contains("/Profile 1/") })
    }

    @Test func copyingTakesTheNewestVersionWithoutChromesSigningData() throws {
        try writeProfiles()
        let scan = ArcExtensionsImport.scan(folder: arc, profiles: profiles, access: access)
        let out = dir.url.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let password = try #require(scan.found.first { $0.id == Self.password })
        try ArcExtensionsImport.copy(password, from: arc, into: out.appending(path: "p"), access: access)
        #expect(try files(in: out.appending(path: "p")) == ["manifest.json", "worker.js"])
        let blocker = try #require(scan.found.first { $0.id == Self.blocker })
        try ArcExtensionsImport.copy(blocker, from: arc, into: out.appending(path: "b"), access: access)
        #expect(try files(in: out.appending(path: "b")) == ["background.html", "manifest.json"], "not 1.9's old.html")
        // Arc's folder is unchanged.
        #expect(FileManager.default.fileExists(atPath: arc.appending(path: "\(folder("Default", Self.password, "4.2.0_0"))/_metadata/verified_contents.json").path))
    }

    @Test func aLinkInsideAnExtensionRefusesItsCopyAndIsNotFollowed() throws {
        try writeProfiles()
        let secret = dir.url.appending(path: "secret.txt")
        try Data("private".utf8).write(to: secret)
        let notes = arc.appending(path: folder("Default", Self.notes, "2.0_0"))
        try FileManager.default.createSymbolicLink(at: notes.appending(path: "leak.txt"), withDestinationURL: secret)
        let found = try #require(ArcExtensionsImport.scan(folder: arc, profiles: [.default], access: access).found.first { $0.id == Self.notes })
        let out = dir.url.appending(path: "out", directoryHint: .isDirectory)
        #expect(throws: ArcExtensionsImport.CopyError.link("leak.txt")) {
            try ArcExtensionsImport.copy(found, from: arc, into: out, access: access)
        }
        #expect(!FileManager.default.fileExists(atPath: out.path), "a refused copy leaves nothing behind")
        #expect(!reads.all.contains(secret.standardizedFileURL.path(percentEncoded: false)))
    }

    @Test func aLinkedManifestOrLocaleIsNeverReadThrough() throws {
        try writeProfiles()
        let outside = dir.url.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let manifest = outside.appending(path: "manifest.json")
        try Data(#"{"manifest_version":3,"name":"Planted","version":"9.0"}"#.utf8).write(to: manifest)
        let messages = outside.appending(path: "messages.json")
        try Data(#"{"extName":{"message":"Planted name"}}"#.utf8).write(to: messages)
        // A newer version folder whose manifest is a link, which would win if it were read.
        let linked = arc.appending(path: folder("Default", Self.blocker, "9.0_0"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked.appending(path: "manifest.json"), withDestinationURL: manifest)
        // The notepad's locale file a link too.
        let english = arc.appending(path: "\(folder("Default", Self.notes, "2.0_0"))/_locales/de/messages.json")
        try FileManager.default.removeItem(at: english)
        try FileManager.default.createSymbolicLink(at: english, withDestinationURL: messages)

        let scan = ArcExtensionsImport.scan(folder: arc, profiles: [.default], access: access)
        #expect(scan.found.first { $0.id == Self.blocker }?.version == "1.10.0", "the linked 9.0 manifest is not read")
        #expect(scan.found.first { $0.id == Self.notes }?.name == "Notepad", "the linked German name is skipped for English")
        #expect(!reads.all.contains { $0.hasPrefix(outside.standardizedFileURL.path(percentEncoded: false)) })
        let opened = reads.all.filter { $0.hasSuffix("/9.0_0/manifest.json") || $0.hasSuffix("/de/messages.json") }
        #expect(opened.isEmpty, "a link is never opened, even by its own path: \(opened)")
    }

    @Test func aRepeatOffersOnlyNewerVersionsAsUpdates() throws {
        try writeProfiles()
        let blocker = try #require(ArcExtensionsImport.scan(folder: arc, profiles: [.default], access: access).found.first { $0.id == Self.blocker })
        #expect(ArcExtensionsImport.offer(blocker, broughtOver: nil) == .new)
        #expect(ArcExtensionsImport.offer(blocker, broughtOver: "1.10.0") == nil)
        #expect(ArcExtensionsImport.offer(blocker, broughtOver: "1.10") == nil, "1.10 and 1.10.0 are the same version")
        #expect(ArcExtensionsImport.offer(blocker, broughtOver: "1.9.0") == .update(from: "1.9.0"))
        #expect(ArcExtensionsImport.offer(blocker, broughtOver: "2.0") == nil, "an older Arc copy never replaces a newer one")
    }

    func files(in url: URL) throws -> [String] {
        let enumerator = try #require(FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]))
        return enumerator.compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map { String($0.standardizedFileURL.path.dropFirst(url.standardizedFileURL.path.count + 1)) }.sorted()
    }
}
