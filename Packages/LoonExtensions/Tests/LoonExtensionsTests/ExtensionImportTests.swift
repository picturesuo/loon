// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonExtensions
import Darwin
import WebKit
import XCTest

/// Install-path security: every hostile package must be refused with nothing left behind.
@MainActor
final class ExtensionImportTests: XCTestCase {
    private var harness: EngineHarness!
    private var work: URL!

    override func setUp() async throws {
        harness = try await EngineHarness()
        work = harness.root.appending(path: "inputs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        await harness?.tearDown()
        harness = nil
    }

    private static let manifest = """
        {"manifest_version": 3, "name": "Import Fixture", "version": "1.0", "background": {"service_worker": "sw.js"}}
        """

    /// Installs and asserts the refusal left no package, staging data or record behind.
    private func assertRefused(
        _ source: URL,
        limits: ExtensionImportLimits = .default,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ check: (Error) -> Void
    ) async throws {
        let profile = try harness.makeProfile()
        let host: ExtensionHost
        if limits == .default {
            host = profile.host
        } else {
            host = try ExtensionHost(configuration: .init(
                profileID: UUID(),
                storageDirectory: profile.storageDirectory.appending(path: "limited"),
                websiteDataStore: profile.host.configuration.websiteDataStore,
                persistsExtensionStorage: false,
                importLimits: limits
            ))
        }
        do {
            _ = try await host.install(from: source)
            XCTFail("install should have been refused", file: file, line: line)
        } catch {
            check(error)
        }
        XCTAssertTrue(host.installedExtensions.isEmpty, file: file, line: line)
        let storage = host.configuration.storageDirectory
        for folder in ["packages", "staging"] {
            let contents = try FileManager.default.contentsOfDirectory(atPath: storage.appending(path: folder).path)
            XCTAssertEqual(contents, [], "\(folder) must be empty after a refused install", file: file, line: line)
        }
    }

    private func zip(_ name: String, _ build: (inout ZipBuilder) -> Void) throws -> URL {
        var builder = ZipBuilder()
        build(&builder)
        let url = work.appending(path: name)
        try builder.write(to: url)
        return url
    }

    private func folder(_ name: String, files: [String: String]) throws -> URL {
        let root = work.appending(path: name, directoryHint: .isDirectory)
        for (path, contents) in files {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
        }
        return root
    }

    // MARK: Accepted packages

    func testZipWithWrappingFolderInstallsAndRuns() async throws {
        let archive = try zip("messenger.zip") { builder in
            try? builder.addDirectory(EngineHarness.fixture("messenger"), prefix: "messenger-1.0/")
            builder.add("__MACOSX/messenger-1.0/._manifest.json", "resource fork noise")
            builder.add("messenger-1.0/.DS_Store", "finder noise", deflate: false)
        }
        let profile = try harness.makeProfile()
        let installed = try await profile.host.install(from: archive)
        XCTAssertTrue(installed.sourceIsArchive)
        XCTAssertEqual(installed.displayName, "Loon Fixture Messenger")
        XCTAssertFalse(installed.isEnabled)

        let package = profile.storageDirectory.appending(path: "packages/\(installed.id.rawValue)")
        let files = try FileManager.default.contentsOfDirectory(atPath: package.path).sorted()
        XCTAssertEqual(files, ["cs.js", "manifest.json", "popup.html", "popup.js", "probe.html", "sw.js"], "junk is dropped and the wrapper is unwrapped")

        try await profile.host.setPermission("storage", .grant(), for: installed.id)
        try await profile.host.setHostAccess("http://127.0.0.1/*", .grant(), for: installed.id)
        try await profile.host.enable(installed.id)
        let tab = try harness.openTab(in: profile)
        try await harness.load(tab, "/page.html")
        let raw = try await harness.waitFor("reply") { try await self.harness.dataset(tab)["loonMessenger"] }
        XCTAssertNotNil((harness.json(raw)?["reply"] as? [String: Any])?["visits"], "the unpacked archive runs in the engine")
    }

    func testArchiveFromSystemZipToolInstalls() async throws {
        let archive = work.appending(path: "system.zip")
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/zip")
        process.currentDirectoryURL = EngineHarness.fixture("observer")
        process.arguments = ["-q", "-r", archive.path, "."]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let profile = try harness.makeProfile()
        let installed = try await profile.host.install(from: archive)
        XCTAssertEqual(installed.displayName, "Loon Fixture Observer")
    }

    func testFolderCopyDropsExecutableBitsAndExtendedAttributes() async throws {
        let source = try folder("exec", files: ["manifest.json": Self.manifest, "sw.js": "", "tool.sh": "#!/bin/sh\necho hi\n"])
        let script = source.appending(path: "tool.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let quarantine = "0081;00000000;Loon;"
        XCTAssertEqual(setxattr(script.path, "com.apple.quarantine", quarantine, quarantine.utf8.count, 0, 0), 0)

        let profile = try harness.makeProfile()
        let installed = try await profile.host.install(from: source)
        let copy = profile.storageDirectory.appending(path: "packages/\(installed.id.rawValue)/tool.sh")
        let permissions = try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o644, "nothing in a package is executable")
        XCTAssertEqual(getxattr(script.path, "com.apple.quarantine", nil, 0, 0, 0), quarantine.utf8.count)
        XCTAssertEqual(getxattr(copy.path, "com.apple.quarantine", nil, 0, 0, 0), -1, "source extended attributes are not copied")
        XCTAssertEqual(try String(contentsOf: script, encoding: .utf8), "#!/bin/sh\necho hi\n", "the source is untouched")
    }

    // MARK: Refused packages

    func testArchiveTraversalIsRefused() async throws {
        for (index, name) in ["../evil.js", "a/../../evil.js", "/tmp/loon-evil.js", "..\\evil.js", "a//b.js", "./manifest.json"].enumerated() {
            let archive = try zip("traversal-\(index).zip") { builder in
                builder.add("manifest.json", Self.manifest)
                builder.add(name, "alert(1)")
            }
            try await assertRefused(archive) {
                guard case .unsafePath = $0 as? ExtensionImportError else { return XCTFail("\(name): \($0)") }
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: harness.root.appending(path: "evil.js").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/tmp/loon-evil.js"))
    }

    func testLocalHeaderThatDisagreesWithDirectoryIsRefused() async throws {
        let archive = try zip("smuggle.zip") { builder in
            builder.add("manifest.json", Self.manifest)
            builder.add(.init(name: "sw.js", data: Data("ok".utf8), localName: "../sw.js"))
        }
        try await assertRefused(archive) {
            guard case .malformedArchive = $0 as? ExtensionImportError else { return XCTFail("\($0)") }
        }
    }

    func testLinksAreRefused() async throws {
        let archive = try zip("symlink.zip") { builder in
            builder.add("manifest.json", Self.manifest)
            builder.add(.init(name: "link.js", data: Data("/etc/passwd".utf8), deflate: false, mode: 0o120777))
        }
        try await assertRefused(archive) { XCTAssertEqual($0 as? ExtensionImportError, .unsupportedEntryType("link.js")) }

        let source = try folder("linked", files: ["manifest.json": Self.manifest])
        try FileManager.default.createSymbolicLink(at: source.appending(path: "secrets"), withDestinationURL: URL(filePath: NSHomeDirectory()))
        try await assertRefused(source) { XCTAssertEqual($0 as? ExtensionImportError, .unsupportedEntryType("secrets")) }
    }

    func testOversizedContentIsRefused() async throws {
        let limits = ExtensionImportLimits(maxArchiveBytes: 64 << 10, maxTotalBytes: 16 << 10, maxFileBytes: 8 << 10, maxEntries: 8)
        let big = String(repeating: "a", count: 12 << 10)

        let oneLargeFile = try folder("large", files: ["manifest.json": Self.manifest, "big.js": big])
        try await assertRefused(oneLargeFile, limits: limits) { XCTAssertEqual($0 as? ExtensionImportError, .fileTooLarge("big.js")) }

        let manySmall = try folder("total", files: ["manifest.json": Self.manifest, "a.js": String(big.prefix(7000)), "b.js": String(big.prefix(7000)), "c.js": String(big.prefix(7000))])
        try await assertRefused(manySmall, limits: limits) { XCTAssertEqual($0 as? ExtensionImportError, .totalSizeTooLarge) }

        let manyEntries = try zip("entries.zip") { builder in
            builder.add("manifest.json", Self.manifest)
            for index in 0..<10 { builder.add("f\(index).js", "") }
        }
        try await assertRefused(manyEntries, limits: limits) { XCTAssertEqual($0 as? ExtensionImportError, .tooManyEntries) }

        let largeArchive = work.appending(path: "large.zip")
        try Data(count: 65 << 10).write(to: largeArchive)
        try await assertRefused(largeArchive, limits: limits) { XCTAssertEqual($0 as? ExtensionImportError, .archiveTooLarge) }
    }

    func testDecompressionBombIsStoppedAtDeclaredSize() async throws {
        // 4 MB of zeros compresses to a few KB but claims to be 100 bytes.
        let archive = try zip("bomb.zip") { builder in
            builder.add("manifest.json", Self.manifest)
            builder.add(.init(name: "bomb.js", data: Data(count: 4 << 20), declaredSize: 100))
        }
        try await assertRefused(archive) {
            guard case .malformedArchive(let detail) = $0 as? ExtensionImportError else { return XCTFail("\($0)") }
            XCTAssertTrue(detail.contains("declared size"), detail)
        }

        // An honest header that is simply too big is refused before any decompression.
        let honest = try zip("honest-bomb.zip") { builder in
            builder.add("manifest.json", Self.manifest)
            builder.add(.init(name: "bomb.js", data: Data(count: 4 << 20)))
        }
        let limits = ExtensionImportLimits(maxTotalBytes: 1 << 20, maxFileBytes: 1 << 20)
        try await assertRefused(honest, limits: limits) { XCTAssertEqual($0 as? ExtensionImportError, .totalSizeTooLarge) }
    }

    func testCorruptedEntryIsRefused() async throws {
        let archive = try zip("crc.zip") { builder in
            builder.add("manifest.json", Self.manifest)
            builder.add(.init(name: "sw.js", data: Data("console.log(1)".utf8), declaredCRC: 0xDEAD_BEEF))
        }
        try await assertRefused(archive) { XCTAssertEqual($0 as? ExtensionImportError, .malformedArchive("checksum mismatch for sw.js")) }

        let truncated = work.appending(path: "truncated.zip")
        try ZipBuilder(entries: [.init(name: "manifest.json", data: Data(Self.manifest.utf8))]).build().prefix(40).write(to: truncated)
        try await assertRefused(truncated) {
            guard case .malformedArchive = $0 as? ExtensionImportError else { return XCTFail("\($0)") }
        }
    }

    func testNativeExecutablesAreRefused() async throws {
        let machO = try Data(contentsOf: URL(filePath: "/bin/echo")).prefix(4096)
        let archive = try zip("native.zip") { builder in
            builder.add("manifest.json", Self.manifest)
            builder.add(.init(name: "helper.wasm", data: machO))
        }
        try await assertRefused(archive) { XCTAssertEqual($0 as? ExtensionImportError, .nativeExecutable("helper.wasm")) }
    }

    func testCaseOnlyDuplicatesAreRefused() async throws {
        let archive = try zip("dupes.zip") { builder in
            builder.add("manifest.json", Self.manifest)
            builder.add("Script.js", "one")
            builder.add("script.js", "two")
        }
        try await assertRefused(archive) { XCTAssertEqual($0 as? ExtensionImportError, .duplicatePath("script.js")) }
    }

    func testUnsupportedFormatsAndManifestsAreRefused() async throws {
        let crx = work.appending(path: "store.crx")
        try (Data("Cr24".utf8) + Data([3, 0, 0, 0]) + Data(count: 64)).write(to: crx)
        try await assertRefused(crx) { XCTAssertEqual($0 as? ExtensionImportError, .crxNotSupported) }

        let text = work.appending(path: "notes.txt")
        try Data("hello".utf8).write(to: text)
        try await assertRefused(text) { XCTAssertEqual($0 as? ExtensionImportError, .unsupportedSourceFormat) }

        try await assertRefused(work.appending(path: "missing")) { XCTAssertEqual($0 as? ExtensionImportError, .sourceNotFound) }

        let noManifest = try folder("no-manifest", files: ["sw.js": ""])
        try await assertRefused(noManifest) { XCTAssertEqual($0 as? ExtensionImportError, .missingManifest) }

        let badJSON = try folder("bad-json", files: ["manifest.json": "{ not json"])
        try await assertRefused(badJSON) { XCTAssertEqual($0 as? ExtensionImportError, .invalidManifest("not valid JSON")) }

        // WebKit would load these with warnings only; the host refuses them.
        let unnamed = try folder("unnamed", files: ["manifest.json": #"{"manifest_version": 3, "name": 42, "version": "1"}"#])
        try await assertRefused(unnamed) { XCTAssertEqual($0 as? ExtensionImportError, .invalidManifest("missing name")) }
        let oldVersion = try folder("mv1", files: ["manifest.json": #"{"manifest_version": 1, "name": "x", "version": "1"}"#])
        try await assertRefused(oldVersion) { XCTAssertEqual($0 as? ExtensionImportError, .invalidManifest("manifest_version must be 2 or 3")) }
    }
}
